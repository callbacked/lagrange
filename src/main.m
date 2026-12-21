// Command-line version, for testing and diagnostics.
#import <AppKit/AppKit.h>
#include <Limelight.h>
#include <getopt.h>

#import "audio.h"
#import "host.h"
#import "input.h"
#import "session.h"

static bool verbose, useInput;

static void logMessage(const char *format, ...) {
    if (verbose) {
        va_list args;
        va_start(args, format);
        vfprintf(stderr, format, args);
        va_end(args);
    }
}

static int die(NSError *error) {
    fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
    return 1;
}

// The CLI reads Moonlight's settings each time. Our keychain copy belongs to the app.
static Pairing *pairing(void) {
    Pairing *found = Pairing.moonlightPairings.firstObject;
    if (!found) {
        fprintf(stderr, "No paired PC found in Moonlight's settings. Pair one in the Moonlight app first.\n");
        exit(1);
    }
    return found;
}

static void usage(void) {
    puts("Usage: lagrange-cli [options]\n"
         "Plays your gaming PC's audio on this Mac, without a stream window.\n\n"
         "  --check        Test the pairing and list apps, then exit\n"
         "  --app NAME     App to start if none runs (default: Desktop)\n"
         "  --input        Control the PC with this keyboard and mouse.\n"
         "                 Option+` switches between Mac and PC\n"
         "  --host-audio   Also play audio on the PC\n"
         "  --buffer MS    Fixed audio buffer, 5 to 200 (default: adapts to the network)\n"
         "  --force        Connect even if Moonlight is open on this Mac\n"
         "  --verbose      Show connection logs");
}

static void showStatus(void) {
    static uint32_t lastVideo;
    AudioStats audio = audioGetStats();
    RTP_VIDEO_STATS video;
    RTP_AUDIO_STATS packets;
    LiGetRTPVideoStats(&video);
    LiGetRTPAudioStats(&packets);
    BOOL live = isatty(STDOUT_FILENO);
    printf("%slevel %3d%%  buffer %2.0f/%2.0f ms  video %u kbps  gaps %u  skips %u  lost %u   ",
           live ? "\r" : "", (int)(audio.peak * 100), audio.bufferMs, audio.targetMs,
           video.byteCountReceived >= lastVideo ? (video.byteCountReceived - lastVideo) / 125 : 0,
           audio.gaps, audio.skips, packets.packetCountFecFailed);
    if (useInput) {
        inputTick();
        InputStats input = inputGetStats();
        printf("control %s  mouse %u/s   ", !input.ready ? "needs permission" : input.controlsPC ? "PC" : "Mac", input.mouseMoves);
    }
    if (!live) {
        printf("\n");
    }
    fflush(stdout);
    lastVideo = video.byteCountReceived;
}

static int check(void) {
    NSError *error = nil;
    Host *host = [[Host alloc] initWithPairing:pairing() error:&error];
    if (!host || ![host connect:&error]) {
        return die(error);
    }
    NSDictionary *apps = [host apps:&error];
    if (!apps) {
        return die(error);
    }
    NSString *running = [apps allKeysForObject:@(host.currentApp)].firstObject;
    printf("Paired with %s (%s)\nApps: %s\nRunning app: %s\n", host.name.UTF8String,
           host.onLocalNetwork ? "local network" : "saved address",
           [apps.allKeys componentsJoinedByString:@", "].UTF8String,
           host.currentApp ? (running ?: @"unknown").UTF8String : "none");
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        BOOL force = NO;
        int bufferMs = 0, option;
        Session *session = [Session new];
        static const struct option options[] = {
            {"check", no_argument, 0, 'c'},      {"app", required_argument, 0, 'a'},
            {"input", no_argument, 0, 'i'},      {"host-audio", no_argument, 0, 'p'},
            {"buffer", required_argument, 0, 'b'}, {"force", no_argument, 0, 'f'},
            {"verbose", no_argument, 0, 'v'},    {"help", no_argument, 0, 'h'}, {0}};
        while ((option = getopt_long(argc, argv, "h", options, NULL)) != -1) {
            switch (option) {
                case 'c': return check();
                case 'a': session.appName = @(optarg); break;
                case 'i': useInput = true; break;
                case 'p': session.hostAudio = YES; break;
                case 'b': bufferMs = atoi(optarg) ?: -1; break;
                case 'f': force = YES; break;
                case 'v': verbose = true; break;
                case 'h': usage(); return 0;
                default: usage(); return 2;
            }
        }
        if (bufferMs != 0 && (bufferMs < 5 || bufferMs > 200)) {
            fprintf(stderr, "--buffer must be from 5 to 200\n");
            return 2;
        }
        if (!force && [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.moonlight-stream.Moonlight"].count) {
            fprintf(stderr, "Moonlight is open on this Mac. Close it first, or use --force.\n");
            return 1;
        }

        session.pairing = pairing();
        LiSetLoggingCallback(logMessage);
        audioSetBufferMs(bufferMs);
        if (useInput && !inputStart()) {
            printf("Keyboard and mouse mode needs the Accessibility permission. Allow your terminal app in\n"
                   "System Settings > Privacy & Security > Accessibility. Audio plays in the meantime.\n");
        }

        NSMutableArray *sources = [NSMutableArray array];
        for (NSNumber *number in @[ @SIGINT, @SIGTERM ]) {
            signal(number.intValue, SIG_IGN);
            dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)number.intValue, 0,
                                                              dispatch_get_main_queue());
            dispatch_source_set_event_handler(source, ^{ session.active = NO; });
            dispatch_resume(source);
            [sources addObject:source];
        }

        __weak Session *weak = session;
        session.onChange = ^{
            Session *s = weak;
            switch (s.state) {
                case SessionConnecting: printf("Connecting...\n"); break;
                case SessionConnected:
                    printf("Connected to %s over the %s. Press Ctrl-C to stop.\n", s.hostName.UTF8String, s.route.UTF8String);
                    break;
                case SessionRetrying: printf("\n%s Retrying...\n", s.message.UTF8String); break;
                case SessionIdle:
                    printf("\n%s\n", (s.message ?: @"Stopped.").UTF8String);
                    exit(s.failed ? 1 : 0);
            }
        };
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
            (void)timer;
            if (weak.state == SessionConnected) {
                showStatus();
            }
        }];
        session.active = YES;
        [NSRunLoop.mainRunLoop run];
    }
}
