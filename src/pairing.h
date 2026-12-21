#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PCAddress : NSObject
@property(nonatomic, readonly) NSString *host;
@property(nonatomic, readonly) uint16_t port;  // HTTP
- (instancetype)initWithHost:(NSString *)host port:(uint16_t)port NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

// What we need to talk to a paired PC: its addresses and certificate, plus the
// client certificate and key that it trusts. Objects never change.
NS_SWIFT_SENDABLE
@interface Pairing : NSObject
@property(nonatomic, readonly) NSString *name;
@property(nonatomic, readonly) NSArray<PCAddress *> *addresses;
@property(nonatomic, readonly) NSData *serverCert, *clientCert, *clientKey;  // PEM

// Reads the PCs that the Moonlight app paired with. This works without the app,
// as long as its settings are still on this Mac.
+ (NSArray<Pairing *> *)moonlightPairings;
// Our own copy, in the login keychain. Returns nil without an error if there is none.
+ (nullable Pairing *)savedPairing:(NSError **)error;
// Two pairings can point at one PC, for example with different addresses.
- (BOOL)isSamePC:(Pairing *)other;
- (BOOL)save:(NSError **)error;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
