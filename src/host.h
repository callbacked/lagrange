#import <Foundation/Foundation.h>

#import "pairing.h"

// Error codes, so the app can suggest the right next step.
typedef NS_ENUM(NSInteger, HostProblem) { HostProblemNone, HostProblemOther, HostProblemUnreachable, HostProblemPairing };

NS_ASSUME_NONNULL_BEGIN

// A connection to a paired PC.
@interface Host : NSObject
@property(readonly) NSString *name;
// connect: sets everything below.
@property(readonly, nullable) NSString *address;
@property(readonly) BOOL onLocalNetwork;
@property(readonly, nullable) NSString *appVersion;
@property(readonly, nullable) NSString *gfeVersion;
@property(readonly) int codecSupport;
@property(readonly) int currentApp;  // 0 if no app runs.

- (nullable instancetype)initWithPairing:(Pairing *)pairing error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
// Finds a reachable address, with the local network first, then checks the certificate and the pairing.
- (BOOL)connect:(NSError **)error;
// Returns app names mapped to app IDs.
- (nullable NSDictionary<NSString *, NSNumber *> *)apps:(NSError **)error;
// Starts the app, or joins the one that runs. Returns the RTSP URL.
- (nullable NSString *)startApp:(int)appId query:(NSString *)query error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
