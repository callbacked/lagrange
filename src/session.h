#import <Foundation/Foundation.h>

#import "host.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SessionState) { SessionIdle, SessionConnecting, SessionConnected, SessionRetrying };

// Plays the PC's audio. It runs on its own thread and reconnects after a drop.
// Use one instance, because moonlight-common-c supports one connection.
// Call every method from the main thread.
NS_SWIFT_UI_ACTOR
@interface Session : NSObject
@property(nonatomic, nullable) Pairing *pairing;         // Set this before active.
@property(nonatomic, copy) NSString *appName;  // Starts if no app runs on the PC.
@property(nonatomic) BOOL hostAudio;           // Also play audio on the PC.
@property(nonatomic) BOOL keepTrying;          // Retry even if the first connection fails.
@property(nonatomic, getter=isActive) BOOL active;              // Set this to start or stop.
@property(nonatomic, copy, nullable) void (^onChange)(void);  // Runs on the main thread.

@property(nonatomic, readonly) SessionState state;
@property(nonatomic, readonly, nullable) NSString *hostName;
@property(nonatomic, readonly, nullable) NSString *runningApp;  // The app on the PC.
@property(nonatomic, readonly, nullable) NSString *route;     // How we reach the PC.
@property(nonatomic, readonly, nullable) NSString *message;   // Last problem, or nil.
@property(nonatomic, readonly) HostProblem problem;  // The kind of problem in message.
@property(nonatomic, readonly) BOOL failed;         // The session stopped because of an error.
@property(nonatomic, readonly) NSInteger networkDelayMs;  // There and back. 0 if unknown.

// Runs the block after the connection fully stops, or now if there is none.
- (void)whenStopped:(void (^)(void))block;
@end

NS_ASSUME_NONNULL_END
