// Saves and reads a pairing in a separate keychain item. The certificate and key are fake.
#import "../src/host.h"

@interface Pairing (Test)
- (instancetype)initWithFields:(NSDictionary *)fields;
@end

static int failures;
static void check(BOOL ok, const char *what) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
    failures += !ok;
}

static void clear(void) {
    SecItemDelete((__bridge CFDictionaryRef)@{(__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
                                              (__bridge id)kSecAttrService : PAIRING_SERVICE});
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) {
            return 2;
        }
        clear();
        NSError *error = nil;
        check(![Pairing savedPairing:&error] && !error, "nothing saved gives no pairing and no error");

        NSData *cert = [NSData dataWithContentsOfFile:@(argv[1])], *key = [NSData dataWithContentsOfFile:@(argv[2])];
        NSMutableDictionary *fields = [@{@"name" : @"TEST-PC", @"addresses" : @[ @{@"host" : @"127.0.0.1", @"port" : @1} ],
                                         @"serverCert" : cert, @"clientCert" : cert, @"clientKey" : key} mutableCopy];
        Pairing *first = [[Pairing alloc] initWithFields:fields];
        check([first save:&error], "saves");
        fields[@"name"] = @"SECOND-PC";
        check([[[Pairing alloc] initWithFields:fields] save:&error], "saves over the old pairing");
        Pairing *read = [Pairing savedPairing:&error];
        check([read.name isEqual:@"SECOND-PC"] && [read.clientKey isEqual:key] && [read.serverCert isEqual:cert] &&
              [read.addresses.firstObject.host isEqual:@"127.0.0.1"] && read.addresses.firstObject.port == 1, "reads back the same values");

        check([read isEqual:[[Pairing alloc] initWithFields:fields]] && ![read isEqual:first] && [read isSamePC:first],
              "a new name makes a different pairing with the same PC");

        Host *host = [[Host alloc] initWithPairing:read error:&error];
        check(host != nil, "a saved pairing loads its certificate and key");
        error = nil;
        check(![host connect:&error] && error.code == HostProblemUnreachable, "a PC that is off counts as unreachable");
        fields[@"clientKey"] = [@"broken" dataUsingEncoding:NSUTF8StringEncoding];
        host = [[Host alloc] initWithPairing:[[Pairing alloc] initWithFields:fields] error:&error];
        check(!host && error.code == HostProblemPairing, "a damaged key counts as a pairing problem");
        fields[@"clientKey"] = nil;
        check(![[Pairing alloc] initWithFields:fields], "a pairing with no key is refused");
        fields[@"clientKey"] = key;
        fields[@"addresses"] = @[ @"junk", @{@"host" : @5}, @{@"host" : @"a", @"port" : @70000} ];
        Pairing *odd = [[Pairing alloc] initWithFields:fields];
        check(odd.addresses.count == 1 && odd.addresses[0].port == 47989, "damaged addresses are dropped or repaired");
        clear();
        check(![Pairing savedPairing:nil], "the test cleans up");
        printf("%d failures\n", failures);
        return failures != 0;
    }
}
