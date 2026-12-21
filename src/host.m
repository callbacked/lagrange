#import "host.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

static BOOL failWith(NSError **error, HostProblem problem, NSString *message) {
    if (error) {
        *error = [NSError errorWithDomain:@"lagrange" code:problem userInfo:@{NSLocalizedDescriptionKey : message}];
    }
    return NO;
}

static BOOL fail(NSError **error, NSString *message) {
    return failWith(error, HostProblemOther, message);
}

static BIO *pemBio(NSData *data) {
    BIO *bio = BIO_new(BIO_s_mem());
    BIO_write(bio, data.bytes, (int)data.length);
    return bio;
}

static X509 *readCert(NSData *data) {
    BIO *bio = pemBio(data);
    X509 *cert = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    BIO_free(bio);
    return cert;
}

// Looks the PC up on the local network. Moonlight may know only a VPN address,
// and a direct route has less delay. The certificate check still applies.
static NSArray<NSString *> *localAddresses(NSString *hostname) {
    NSMutableArray *found = [NSMutableArray array];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSString *name = [hostname stringByAppendingString:@".local"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct addrinfo hints = {.ai_family = AF_INET, .ai_socktype = SOCK_STREAM}, *list = NULL;
        NSMutableArray *addresses = [NSMutableArray array];
        if (getaddrinfo(name.UTF8String, NULL, &hints, &list) == 0) {
            for (struct addrinfo *ai = list; ai; ai = ai->ai_next) {
                char text[INET_ADDRSTRLEN];
                struct sockaddr_in *in = (struct sockaddr_in *)ai->ai_addr;
                if (inet_ntop(AF_INET, &in->sin_addr, text, sizeof(text)) && ![addresses containsObject:@(text)]) {
                    [addresses addObject:@(text)];
                }
            }
            freeaddrinfo(list);
        }
        @synchronized(found) {
            [found addObjectsFromArray:addresses];
        }
        dispatch_semaphore_signal(done);
    });
    // Away from home nothing answers, so do not wait long.
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    @synchronized(found) {
        return [found copy];
    }
}

static int openSocket(NSString *address, int port, int connectTimeoutMs, int readTimeoutSec) {
    struct addrinfo hints = {.ai_socktype = SOCK_STREAM}, *list = NULL;
    if (getaddrinfo(address.UTF8String, @(port).stringValue.UTF8String, &hints, &list) != 0) {
        return -1;
    }
    int fd = -1;
    for (struct addrinfo *ai = list; ai && fd < 0; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) {
            continue;
        }
        fcntl(fd, F_SETFL, O_NONBLOCK);
        int err = 0;
        socklen_t len = sizeof(err);
        struct pollfd pfd = {.fd = fd, .events = POLLOUT};
        if (connect(fd, ai->ai_addr, ai->ai_addrlen) != 0 &&
            (errno != EINPROGRESS || poll(&pfd, 1, connectTimeoutMs) != 1 ||
             getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0 || err != 0)) {
            close(fd);
            fd = -1;
        }
    }
    freeaddrinfo(list);
    if (fd >= 0) {
        fcntl(fd, F_SETFL, 0);
        struct timeval tv = {.tv_sec = readTimeoutSec};
        int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    }
    return fd;
}

@implementation Host {
    SSL_CTX *_ssl;
    X509 *_serverCert;
    NSArray<PCAddress *> *_candidates;
    int _httpsPort;
}

- (instancetype)initWithPairing:(Pairing *)pairing error:(NSError **)error {
    if ((self = [super init])) {
        _name = pairing.name;
        _candidates = pairing.addresses;
        _serverCert = readCert(pairing.serverCert);
        if (![self loadIdentity:pairing] || !_serverCert) {
            failWith(error, HostProblemPairing, @"The saved pairing is damaged. Set up the PC again.");
            return nil;
        }
    }
    return self;
}

- (void)dealloc {
    SSL_CTX_free(_ssl);
    X509_free(_serverCert);
}

- (BOOL)loadIdentity:(Pairing *)pairing {
    X509 *cert = readCert(pairing.clientCert);
    BIO *bio = pemBio(pairing.clientKey);
    EVP_PKEY *key = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
    BIO_free(bio);
    _ssl = SSL_CTX_new(TLS_client_method());
    // The PC's certificate is self-signed. request:... compares it to the
    // paired certificate before it sends anything.
    SSL_CTX_set_verify(_ssl, SSL_VERIFY_NONE, NULL);
    BOOL ok = cert && key && SSL_CTX_use_certificate(_ssl, cert) == 1 && SSL_CTX_use_PrivateKey(_ssl, key) == 1;
    X509_free(cert);
    EVP_PKEY_free(key);
    ERR_clear_error();
    return ok;
}

- (NSXMLElement *)request:(NSString *)path
                    query:(NSString *)query
                  address:(NSString *)address
                     port:(int)port
                      tls:(BOOL)tls
           connectTimeout:(int)connectTimeoutMs
                  timeout:(int)timeout
                    error:(NSError **)error {
    int fd = openSocket(address, port, connectTimeoutMs, timeout);
    if (fd < 0) {
        failWith(error, HostProblemUnreachable, @"The PC did not answer.");
        return nil;
    }

    SSL *ssl = NULL;
    NSString *problem = nil;
    HostProblem kind = HostProblemOther;
    NSMutableData *response = [NSMutableData data];
    if (tls) {
        ssl = SSL_new(_ssl);
        SSL_set_fd(ssl, fd);
        if (SSL_connect(ssl) != 1) {
            problem = @"The TLS handshake failed.";
        } else {
            X509 *peer = SSL_get1_peer_certificate(ssl);
            if (!peer || X509_cmp(peer, _serverCert) != 0) {
                problem = @"The PC's certificate does not match the paired one. Pair again in Moonlight.";
                kind = HostProblemPairing;
            }
            X509_free(peer);
        }
    }

    if (!problem) {
        NSString *text = [NSString stringWithFormat:
            @"GET /%@?uniqueid=0123456789ABCDEF&uuid=%@%@ HTTP/1.1\r\nHost: %@:%d\r\nConnection: close\r\n\r\n",
            path, [NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""], query ?: @"", address, port];
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        ssize_t sent = ssl ? SSL_write(ssl, data.bytes, (int)data.length) : send(fd, data.bytes, data.length, 0);
        if (sent != (ssize_t)data.length) {
            problem = @"Could not send the request.";
        }
        char buffer[8192];
        ssize_t n;
        while (!problem && (n = ssl ? SSL_read(ssl, buffer, sizeof(buffer)) : recv(fd, buffer, sizeof(buffer), 0)) > 0) {
            [response appendBytes:buffer length:(NSUInteger)n];
        }
    }
    if (ssl) {
        SSL_shutdown(ssl);
        SSL_free(ssl);
    }
    close(fd);
    ERR_clear_error();

    NSRange split = [response rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding]
                                  options:0 range:NSMakeRange(0, response.length)];
    NSXMLElement *root = nil;
    if (!problem && split.location != NSNotFound) {
        NSData *body = [response subdataWithRange:NSMakeRange(NSMaxRange(split), response.length - NSMaxRange(split))];
        root = [[NSXMLDocument alloc] initWithData:body options:NSXMLNodeLoadExternalEntitiesNever error:nil].rootElement;
    }
    if (!root) {
        failWith(error, kind, problem ?: [NSString stringWithFormat:@"The PC sent no valid reply to /%@.", path]);
        return nil;
    }
    NSString *status = [root attributeForName:@"status_code"].stringValue;
    if (status.intValue != 200) {
        // Sunshine sends 401 when it no longer knows our certificate.
        failWith(error, status.intValue == 401 ? HostProblemPairing : HostProblemOther,
                 [NSString stringWithFormat:@"Sunshine refused /%@: %@ (%@)", path,
                     [root attributeForName:@"status_message"].stringValue ?: @"no reason given", status]);
        return nil;
    }
    return root;
}

static NSString *child(NSXMLElement *element, NSString *name) {
    return [element elementsForName:name].firstObject.stringValue;
}

- (BOOL)connect:(NSError **)error {
    NSMutableArray<PCAddress *> *candidates = [NSMutableArray array];
    for (NSString *address in localAddresses(_name)) {
        [candidates addObject:[[PCAddress alloc] initWithHost:address port:_candidates.firstObject.port ?: 47989]];
    }
    NSUInteger localCount = candidates.count;
    failWith(error, HostProblemUnreachable, @"The PC did not answer.");
    [candidates addObjectsFromArray:_candidates];

    for (NSUInteger i = 0; i < candidates.count; i++) {
        PCAddress *candidate = candidates[i];
        BOOL local = i < localCount;
        NSXMLElement *info = [self request:@"serverinfo" query:nil address:candidate.host port:candidate.port
                                       tls:NO connectTimeout:local ? 500 : 2000 timeout:5 error:error];
        if (!info) {
            continue;
        }
        _address = candidate.host;
        _httpsPort = child(info, @"HttpsPort").intValue ?: 47984;
        info = [self request:@"serverinfo" query:nil address:_address port:_httpsPort tls:YES connectTimeout:2000 timeout:5 error:error];
        if (!info) {
            if (local) {
                continue;  // Another device may use this name. Try the saved addresses.
            }
            return NO;
        }
        _onLocalNetwork = local;
        if (child(info, @"PairStatus").intValue != 1) {
            return failWith(error, HostProblemPairing, @"Sunshine does not accept this pairing. Pair again in Moonlight.");
        }
        _appVersion = child(info, @"appversion");
        _gfeVersion = child(info, @"GfeVersion");
        _codecSupport = child(info, @"ServerCodecModeSupport").intValue;
        _currentApp = [child(info, @"state") hasSuffix:@"_SERVER_BUSY"] ? child(info, @"currentgame").intValue : 0;
        return YES;
    }
    return NO;
}

- (NSDictionary<NSString *, NSNumber *> *)apps:(NSError **)error {
    NSXMLElement *root = [self request:@"applist" query:nil address:_address port:_httpsPort tls:YES connectTimeout:2000 timeout:5 error:error];
    if (!root) {
        return nil;
    }
    NSMutableDictionary *apps = [NSMutableDictionary dictionary];
    for (NSXMLElement *app in [root elementsForName:@"App"]) {
        apps[child(app, @"AppTitle") ?: @""] = @(child(app, @"ID").intValue);
    }
    return apps;
}

- (NSString *)startApp:(int)appId query:(NSString *)query error:(NSError **)error {
    NSXMLElement *root = [self request:_currentApp ? @"resume" : @"launch"
                                 query:[NSString stringWithFormat:@"&appid=%d%@", appId, query]
                               address:_address port:_httpsPort tls:YES connectTimeout:2000 timeout:60 error:error];
    if (!root) {
        return nil;
    }
    NSString *url = child(root, @"sessionUrl0");
    if (!url) {
        fail(error, @"Sunshine did not return a session address.");
    }
    return url;
}
@end
