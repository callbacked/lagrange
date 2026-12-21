#import "pairing.h"

#import <Security/Security.h>

#ifndef PAIRING_SERVICE
#define PAIRING_SERVICE @"app.lagrange.pairing"
#endif
#define PREFS CFSTR("com.moonlight-stream.Moonlight")

static id pref(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, PREFS));
}

static NSString *text(id value) {
    return [value isKindOfClass:NSString.class] && [value length] ? value : nil;
}

static NSData *bytes(id value) {
    NSData *data = [value isKindOfClass:NSString.class] ? [value dataUsingEncoding:NSUTF8StringEncoding] : value;
    return [data isKindOfClass:NSData.class] && data.length ? data : nil;
}

static const int kDefaultPort = 47989;

// Settings and keychain data come from outside, so check every type.
static NSArray<PCAddress *> *readAddresses(id value) {
    NSMutableArray<PCAddress *> *addresses = [NSMutableArray array];
    for (id item in [value isKindOfClass:NSArray.class] ? value : @[]) {
        NSDictionary *entry = [item isKindOfClass:NSDictionary.class] ? item : nil;
        NSString *host = text(entry[@"host"]);
        id port = entry[@"port"];
        int number = [port respondsToSelector:@selector(intValue)] ? [port intValue] : 0;
        if (host) {
            [addresses addObject:[[PCAddress alloc] initWithHost:host port:(uint16_t)(number > 0 && number <= UINT16_MAX ? number : kDefaultPort)]];
        }
    }
    return addresses;
}

static NSMutableDictionary *keychainItem(void) {
    return [@{(__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
              (__bridge id)kSecAttrService : PAIRING_SERVICE,
              (__bridge id)kSecAttrAccount : @"pc"} mutableCopy];
}

static NSError *keychainError(OSStatus status) {
    NSString *reason = CFBridgingRelease(SecCopyErrorMessageString(status, NULL)) ?: @(status).stringValue;
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey : reason}];
}

@implementation PCAddress
- (instancetype)initWithHost:(NSString *)host port:(uint16_t)port {
    if ((self = [super init])) {
        _host = [host copy];
        _port = port;
    }
    return self;
}
@end

@implementation Pairing

- (instancetype)initWithFields:(NSDictionary *)fields {
    if (![fields isKindOfClass:NSDictionary.class] || !(self = [super init])) {
        return nil;
    }
    _name = text(fields[@"name"]);
    _serverCert = bytes(fields[@"serverCert"]);
    _clientCert = bytes(fields[@"clientCert"]);
    _clientKey = bytes(fields[@"clientKey"]);
    _addresses = readAddresses(fields[@"addresses"]);
    return _name && _serverCert && _clientCert && _clientKey ? self : nil;
}

+ (NSArray<Pairing *> *)moonlightPairings {
    CFPreferencesAppSynchronize(PREFS);  // The user may pair while our window is open.
    NSMutableArray *found = [NSMutableArray array];
    int count = [pref(@"hosts.size") intValue];
    for (int i = 1; i <= count; i++) {
        NSString *prefix = [NSString stringWithFormat:@"hosts.%d.", i];
        NSMutableArray *addresses = [NSMutableArray array];
        for (NSString *kind in @[ @"local", @"manual", @"remote" ]) {
            NSMutableDictionary *entry = [NSMutableDictionary dictionary];
            entry[@"host"] = pref([NSString stringWithFormat:@"%@%@address", prefix, kind]);
            entry[@"port"] = pref([NSString stringWithFormat:@"%@%@port", prefix, kind]);
            if (![addresses containsObject:entry]) {
                [addresses addObject:entry];
            }
        }
        NSMutableDictionary *fields = [@{@"addresses" : addresses} mutableCopy];
        fields[@"name"] = text(pref([prefix stringByAppendingString:@"hostname"])) ?: @"PC";
        fields[@"serverCert"] = pref([prefix stringByAppendingString:@"srvcert"]);
        fields[@"clientCert"] = pref(@"certificate");
        fields[@"clientKey"] = pref(@"key");
        Pairing *pairing = [[Pairing alloc] initWithFields:fields];
        if (pairing) {
            [found addObject:pairing];
        }
    }
    return found;
}

+ (Pairing *)savedPairing:(NSError **)error {
    NSMutableDictionary *query = keychainItem();
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    NSData *data = CFBridgingRelease(result);
    if (status != errSecSuccess) {
        if (error && status != errSecItemNotFound) {
            *error = keychainError(status);
        }
        return nil;
    }
    id fields = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:error];
    Pairing *pairing = [[Pairing alloc] initWithFields:fields];
    if (!pairing && fields && error) {
        *error = keychainError(errSecDecode);
    }
    return pairing;
}

- (NSDictionary *)fields {
    NSMutableArray<NSDictionary *> *addresses = [NSMutableArray array];
    for (PCAddress *address in _addresses) {
        [addresses addObject:@{@"host" : address.host, @"port" : @(address.port)}];
    }
    return @{@"name" : _name, @"addresses" : addresses, @"serverCert" : _serverCert,
                             @"clientCert" : _clientCert, @"clientKey" : _clientKey};
}

- (BOOL)isSamePC:(Pairing *)other {
    return [_serverCert isEqual:other.serverCert];
}

- (BOOL)isEqual:(id)other {
    return [other isKindOfClass:Pairing.class] && [self.fields isEqual:[other fields]];
}

- (NSUInteger)hash {
    return _serverCert.hash;
}

- (BOOL)save:(NSError **)error {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:self.fields format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data) {
        return NO;
    }
    NSMutableDictionary *item = keychainItem();
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)item, (__bridge CFDictionaryRef)@{(__bridge id)kSecValueData : data});
    if (status == errSecItemNotFound) {
        item[(__bridge id)kSecValueData] = data;
        item[(__bridge id)kSecAttrLabel] = @"Lagrange pairing";
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status != errSecSuccess && error) {
        *error = keychainError(status);
    }
    return status == errSecSuccess;
}
@end
