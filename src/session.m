#import "session.h"

#include <Limelight.h>
#include <os/lock.h>
#include <stdatomic.h>

#import "audio.h"
#import "host.h"
#import "input.h"

typedef enum { ResultStopped, ResultEnded, ResultDropped, ResultFailed } Result;

// The library's callbacks have no context argument, so this state is global.
static dispatch_semaphore_t wake;
static _Atomic int dropCode;
static _Atomic bool wanted, connecting, dropped, ended;

// The library's delay counter exists only during a connection.
static os_unfair_lock delayLock = OS_UNFAIR_LOCK_INIT;
static bool hasDelay;

static void setHasDelay(bool now) {
    os_unfair_lock_lock(&delayLock);
    hasDelay = now;
    os_unfair_lock_unlock(&delayLock);
}

static void terminated(int code) {
    dropCode = code;
    if (code) {
        dropped = true;
    } else {
        ended = true;
    }
    dispatch_semaphore_signal(wake);
}

static NSError *makeError(NSString *message) {
    return [NSError errorWithDomain:@"lagrange" code:HostProblemOther userInfo:@{NSLocalizedDescriptionKey : message}];
}

static Result failed(NSError **error, NSString *message) {
    if (error) {
        *error = makeError(message);
    }
    return ResultFailed;
}

static NSString *streamQuery(const STREAM_CONFIGURATION *config, BOOL hostAudio) {
    NSMutableString *key = [NSMutableString string];
    for (size_t i = 0; i < sizeof(config->remoteInputAesKey); i++) {
        [key appendFormat:@"%02x", (unsigned char)config->remoteInputAesKey[i]];
    }
    uint32_t keyId;
    memcpy(&keyId, config->remoteInputAesIv, sizeof(keyId));
    // sops=0 stops Sunshine from changing the PC's display resolution.
    // continuousAudio=1 keeps packets coming when the PC is silent.
    return [NSString stringWithFormat:
        @"&mode=%dx%dx%d&additionalStates=1&sops=0&rikey=%@&rikeyid=%d&localAudioPlayMode=%d"
         "&surroundAudioInfo=%d&remoteControllersBitmap=0&gcmap=0&gcpersist=0&continuousAudio=1%s",
        config->width, config->height, config->fps, key, (int)ntohl(keyId), hostAudio ? 1 : 0,
        SURROUNDAUDIOINFO_FROM_AUDIO_CONFIGURATION(config->audioConfiguration), LiGetLaunchUrlQueryParameters()];
}

@implementation Session {
    dispatch_queue_t _queue;
    BOOL _running;
    NSMutableArray<void (^)(void)> *_stopBlocks;
}

- (instancetype)init {
    if ((self = [super init])) {
        wake = dispatch_semaphore_create(0);
        _queue = dispatch_queue_create("session", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0));
        _stopBlocks = [NSMutableArray array];
        _appName = @"Desktop";
    }
    return self;
}

- (void)setActive:(BOOL)active {
    if (active == _active) {
        return;
    }
    _active = active;
    wanted = active;
    if (active) {
        [self startWorker];
    } else {
        if (connecting) {
            LiInterruptConnection();
        }
        dispatch_semaphore_signal(wake);
    }
}

- (NSInteger)networkDelayMs {
    uint32_t delay = 0, variance = 0;
    os_unfair_lock_lock(&delayLock);
    bool known = hasDelay && LiGetEstimatedRttInfo(&delay, &variance);
    os_unfair_lock_unlock(&delayLock);
    return known ? delay : 0;
}

- (void)whenStopped:(void (^)(void))block {
    if (_running) {
        [_stopBlocks addObject:block];
    } else {
        block();
    }
}

- (void)startWorker {
    if (_running) {
        return;  // The old worker is still stopping. It starts a new one when it ends.
    }
    _running = YES;
    _failed = NO;
    NSString *appName = _appName;
    Pairing *pairing = _pairing;
    BOOL hostAudio = _hostAudio, keepTrying = _keepTrying;
    dispatch_async(_queue, ^{
        NSError *problem = nil;
        Result result = [self runWithPairing:pairing app:appName hostAudio:hostAudio keepTrying:keepTrying problem:&problem];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_running = NO;
            if (result != ResultStopped) {
                self->_active = NO;
                wanted = false;
                self->_failed = result == ResultFailed;
            }
            NSArray *blocks = [self->_stopBlocks copy];
            [self->_stopBlocks removeAllObjects];
            [self setState:SessionIdle problem:problem];
            for (void (^block)(void) in blocks) {
                block();
            }
            if (self->_active) {
                [self startWorker];
            }
        });
    });
}

- (void)setState:(SessionState)state problem:(NSError *)problem {
    _state = state;
    _message = problem.localizedDescription;
    _problem = problem ? problem.code : HostProblemNone;
    if (_onChange) {
        _onChange();
    }
}

- (void)report:(SessionState)state problem:(NSError *)problem {
    dispatch_async(dispatch_get_main_queue(), ^{ [self setState:state problem:problem]; });
}

// Everything below runs on the worker queue.

- (Result)runWithPairing:(Pairing *)pairing app:(NSString *)appName hostAudio:(BOOL)hostAudio
              keepTrying:(BOOL)keepTrying problem:(NSError **)problem {
    // Stop macOS from slowing the app down in the background.
    id activity = [NSProcessInfo.processInfo
        beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                          reason:@"Playing audio"];
    Result result = ResultStopped;
    NSError *lastError = nil;  // Outlives the pool below. *problem would not.
    int delay = 1;
    [self report:SessionConnecting problem:nil];
    while (wanted) {
        @autoreleasepool {
            while (dispatch_semaphore_wait(wake, DISPATCH_TIME_NOW) == 0) {}
            NSError *error = nil;
            result = [self connectTo:pairing app:appName hostAudio:hostAudio error:&error];
            if (result == ResultStopped || result == ResultEnded || (result == ResultFailed && !keepTrying)) {
                lastError = result == ResultEnded ? makeError(@"The PC ended the session.") : error;
                break;
            }
            if (result == ResultDropped) {
                keepTrying = YES;
                delay = 1;
                [self report:SessionRetrying problem:makeError([NSString stringWithFormat:@"The connection dropped (error %d).", dropCode])];
            } else {
                [self report:SessionRetrying problem:error];
            }
            if (wanted) {
                dispatch_semaphore_wait(wake, dispatch_time(DISPATCH_TIME_NOW, delay * (int64_t)NSEC_PER_SEC));
            }
            delay = MIN(delay * 2, 5);
        }
    }
    [NSProcessInfo.processInfo endActivity:activity];
    if (problem) {
        *problem = lastError;
    }
    return wanted ? result : ResultStopped;
}

- (Result)connectTo:(Pairing *)pairing app:(NSString *)appName hostAudio:(BOOL)hostAudio error:(NSError **)error {
    Host *host = [[Host alloc] initWithPairing:pairing error:error];
    if (!host || ![host connect:error]) {
        return ResultFailed;
    }
    NSDictionary *apps = [host apps:error];
    if (!apps) {
        return ResultFailed;
    }
    int appId = host.currentApp ?: [apps[appName] intValue];
    if (!appId) {
        return failed(error, [NSString stringWithFormat:@"The PC has no app named \"%@\".", appName]);
    }
    NSString *running = [apps allKeysForObject:@(appId)].firstObject ?: appName;

    // Sunshine always sends video, so ask for as little as possible.
    STREAM_CONFIGURATION config;
    LiInitializeStreamConfiguration(&config);
    config.width = 640;
    config.height = 360;
    config.fps = 10;
    config.bitrate = 1000;
    config.packetSize = 1024;
    config.streamingRemotely = STREAM_CFG_AUTO;
    config.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    config.supportedVideoFormats = VIDEO_FORMAT_H264;
    config.encryptionFlags = ENCFLG_AUDIO;
    arc4random_buf(config.remoteInputAesKey, sizeof(config.remoteInputAesKey));
    arc4random_buf(config.remoteInputAesIv, 4);

    if (!wanted) {
        return ResultStopped;
    }
    NSString *url = [host startApp:appId query:streamQuery(&config, hostAudio) error:error];
    if (!url) {
        return ResultFailed;
    }

    SERVER_INFORMATION server;
    LiInitializeServerInformation(&server);
    server.address = host.address.UTF8String;
    server.serverInfoAppVersion = host.appVersion.UTF8String;
    server.serverInfoGfeVersion = host.gfeVersion.UTF8String;
    server.rtspSessionUrl = url.UTF8String;
    server.serverCodecModeSupport = host.codecSupport;

    CONNECTION_LISTENER_CALLBACKS listener;
    LiInitializeConnectionCallbacks(&listener);
    listener.connectionTerminated = terminated;

    dropped = ended = false;
    connecting = true;
    // With no video callbacks, the library receives frames and discards them.
    int code = wanted ? LiStartConnection(&server, &config, &listener, NULL, &audioCallbacks, NULL, 0, NULL, 0) : -1;
    connecting = false;
    if (code != 0) {
        Result result = failed(error, [NSString stringWithFormat:@"Could not start the audio stream (error %d).", code]);
        return wanted ? result : ResultStopped;
    }

    inputSetConnected(true);
    setHasDelay(true);
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_hostName = host.name;
        self->_runningApp = running;
        self->_route = host.onLocalNetwork ? @"local network" : @"saved address";
        [self setState:SessionConnected problem:nil];
    });
    while (wanted && !dropped && !ended) {
        dispatch_semaphore_wait(wake, DISPATCH_TIME_FOREVER);
    }
    inputSetConnected(false);
    setHasDelay(false);
    LiStopConnection();
    return !wanted ? ResultStopped : ended ? ResultEnded : ResultDropped;
}
@end
