// Menu bar app.
#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>
#include <Limelight.h>

#import "audio.h"
#import "input.h"
#import "session.h"
#import "LagrangeUI-Swift.h"

static NSString *const kMoonlight = @"com.moonlight-stream.Moonlight";
static NSString *const kMoonlightSite = @"https://moonlight-stream.org";
static NSString *const kListen = @"listen", *const kHostAudio = @"hostAudio";

static void discardLog(const char *format, ...) { (void)format; }

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate, MainWindowDelegate>
@end

@implementation AppDelegate {
    Session *_session;
    Pairing *_saved;  // The pairing in our keychain.
    MainWindow *_window;
    NSStatusItem *_item;
    NSMenuItem *_status, *_show, *_pcs, *_listen, *_control, *_clipboard, *_moonlight, *_hostAudio, *_login;
    NSImage *_audioIcon, *_controlIcon;
    BOOL _switching;  // Moonlight is about to open.
}

- (NSMenuItem *)add:(NSString *)title action:(SEL)action to:(NSMenu *)menu {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    return item;
}

- (NSImage *)menuIcon:(NSString *)name description:(NSString *)description {
    NSImage *image = [[NSImage alloc] initWithContentsOfURL:[NSBundle.mainBundle URLForResource:name withExtension:@"svg"]];
    image.size = NSMakeSize(20, 20);
    image.template = YES;
    image.accessibilityDescription = description;
    return image;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    LiSetLoggingCallback(discardLog);

    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    menu.delegate = self;
    _status = [self add:@"" action:nil to:menu];
    _status.enabled = NO;
    _show = [self add:@"" action:@selector(showWindow) to:menu];
    _pcs = [self add:@"PC" action:nil to:menu];
    _pcs.submenu = [NSMenu new];
    [menu addItem:NSMenuItem.separatorItem];
    _listen = [self add:@"Listen to PC" action:@selector(toggleListen) to:menu];
    _control = [self add:@"Control PC with Keyboard and Mouse" action:@selector(toggleControl) to:menu];
    _control.keyEquivalent = @"`";
    _control.keyEquivalentModifierMask = NSEventModifierFlagOption;
    _clipboard = [self add:@"Type Clipboard on PC" action:@selector(typeClipboard) to:menu];
    _clipboard.keyEquivalent = @"v";
    _clipboard.keyEquivalentModifierMask = NSEventModifierFlagOption;
    _moonlight = [self add:@"Switch to Moonlight" action:@selector(switchToMoonlight) to:menu];
    [menu addItem:NSMenuItem.separatorItem];
    _hostAudio = [self add:@"Keep PC Speakers On" action:@selector(toggleHostAudio) to:menu];
    _login = [self add:@"Open at Login" action:@selector(toggleLogin) to:menu];
    [menu addItem:NSMenuItem.separatorItem];
    [self add:@"Quit Lagrange" action:@selector(quit) to:menu];

    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.menu = menu;
    _audioIcon = [self menuIcon:@"MenuAudio" description:@"Lagrange"];
    _controlIcon = [self menuIcon:@"MenuControl" description:@"Lagrange, controlling the PC"];

    _session = [Session new];
    _session.keepTrying = YES;
    _session.hostAudio = [NSUserDefaults.standardUserDefaults boolForKey:kHostAudio];
    // Hold Option during launch, or pass --first-run, to see what a new user sees.
    // The saved pairing stays until a PC connects.
    BOOL firstRun = [NSProcessInfo.processInfo.arguments containsObject:@"--first-run"] ||
                    (NSEvent.modifierFlags & NSEventModifierFlagOption);
    NSError *error = nil;
    _saved = firstRun ? nil : [Pairing savedPairing:&error];
    if (error) {
        NSLog(@"Could not read the saved pairing: %@", error.localizedDescription);
    }
    _session.pairing = _saved;
    _window = [[MainWindow alloc] initWithSession:_session delegate:self];
    __weak AppDelegate *weak = self;
    _session.onChange = ^{ [weak sessionChanged]; };

    // Moonlight plays the same audio, so pause while it is open.
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSNotificationName name in @[ NSWorkspaceDidLaunchApplicationNotification, NSWorkspaceDidTerminateApplicationNotification ]) {
        [center addObserver:self selector:@selector(appsChanged:) name:name object:nil];
    }
    NSTimer *timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) {
        (void)t;
        inputTick();
        [weak refresh];
    }];
    timer.tolerance = 0.2;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];  // Also runs while the menu is open.
    [self update];
    if (!_saved) {
        [self showWindow];
    }
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app, (void)visible;
    // The menu bar can hide our icon, so opening the app again must show something.
    [self showWindow];
    return NO;
}

- (void)showWindow {
    [_window show];
}

- (Pairing *)savedPairing {
    return _saved;
}

- (void)mainWindowDidChoose:(Pairing *)pairing {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kListen];
    [self usePairing:pairing];
}

- (void)mainWindowDidCancel {
    [self usePairing:_saved];
}

- (void)choosePCFromMenu:(NSMenuItem *)item {
    Pairing *pairing = item.representedObject;
    if (![pairing isSamePC:_session.pairing]) {
        [self mainWindowDidChoose:pairing];
        [_window follow:pairing];
    }
}

// Lists the PCs from Moonlight, if there is a choice.
- (void)updatePCMenu {
    NSArray<Pairing *> *found = Pairing.moonlightPairings;
    _pcs.hidden = found.count < 2;
    [_pcs.submenu removeAllItems];
    for (Pairing *pairing in _pcs.hidden ? @[] : found) {
        NSMenuItem *item = [self add:pairing.name action:@selector(choosePCFromMenu:) to:_pcs.submenu];
        item.representedObject = pairing;
        item.state = _session.pairing && [pairing isSamePC:_session.pairing] ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)usePairing:(Pairing *)pairing {
    _session.active = NO;
    [_session whenStopped:^{
        self->_session.pairing = pairing;
        [self update];
    }];
}

// Saves a new pairing only after it works, so a bad one never replaces a good one.
- (void)savePairingIfNew {
    Pairing *pairing = _session.pairing;
    if (_session.state != SessionConnected || !pairing || pairing == _saved) {
        return;
    }
    NSError *error = nil;
    if ([pairing save:&error]) {
        _saved = pairing;
    } else {
        NSLog(@"Could not save the pairing: %@", error.localizedDescription);
        [_window showSaveProblem:error.localizedDescription];
    }
}

- (BOOL)wantsAudio {
    return [NSUserDefaults.standardUserDefaults boolForKey:kListen];
}

- (BOOL)moonlightIsOpen {
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:kMoonlight]) {
        if (!app.terminated) {
            return YES;
        }
    }
    return NO;
}

- (void)update {
    _session.active = _session.pairing && self.wantsAudio && !_switching && !self.moonlightIsOpen;
    [self refresh];
}

- (void)sessionChanged {
    // The PC ended the session, so do not start a new one by surprise.
    if (_session.state == SessionIdle && _session.message && !_session.active) {
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:kListen];
    }
    [self savePairingIfNew];
    [self refresh];
}

- (void)appsChanged:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if ([app.bundleIdentifier isEqual:kMoonlight]) {
        _switching = NO;
        [self update];
    }
}

- (NSString *)statusText {
    switch (_session.state) {
        case SessionConnecting: return @"Connecting…";
        case SessionRetrying: return [NSString stringWithFormat:@"%@ Retrying…", _session.message];
        case SessionConnected: {
            AudioStats audio = audioGetStats();
            return [NSString stringWithFormat:@"%@ · %@ · %.0f ms buffer", _session.hostName, _session.route, audio.bufferMs];
        }
        case SessionIdle: break;
    }
    if (!_session.pairing) {
        return @"No PC set up yet";
    }
    if (self.wantsAudio && self.moonlightIsOpen) {
        return @"Paused while Moonlight is open";
    }
    return _session.message ?: @"Not listening";
}

- (void)refresh {
    InputStats input = inputGetStats();
    BOOL connected = _session.state == SessionConnected;
    _status.title = self.statusText;
    _show.title = _session.pairing ? @"Show Status…" : @"Set Up PC…";
    _listen.state = self.wantsAudio ? NSControlStateValueOn : NSControlStateValueOff;
    _control.state = input.controlsPC ? NSControlStateValueOn : NSControlStateValueOff;
    _control.enabled = connected;
    _clipboard.enabled = connected;
    _moonlight.title = self.moonlightURL ? @"Switch to Moonlight" : @"Get Moonlight…";
    _hostAudio.state = _session.hostAudio ? NSControlStateValueOn : NSControlStateValueOff;
    _login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;

    _item.button.image = input.controlsPC ? _controlIcon : _audioIcon;
    _item.button.appearsDisabled = !connected;
    _item.button.toolTip = _status.title;
    [_window refreshWithMoonlightOpen:self.moonlightIsOpen];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    (void)menu;
    [self updatePCMenu];
    [self refresh];
}

- (void)toggleListen {
    if (!_session.pairing) {
        [self showWindow];
        return;
    }
    [NSUserDefaults.standardUserDefaults setBool:!self.wantsAudio forKey:kListen];
    [self update];
}

- (void)toggleControl {
    // The first use asks for the Accessibility permission.
    if (inputStart()) {
        inputToggle();
    }
    [self refresh];
}

- (void)typeClipboard {
    inputTypeClipboard();
}

- (void)toggleHostAudio {
    _session.hostAudio = !_session.hostAudio;
    [NSUserDefaults.standardUserDefaults setBool:_session.hostAudio forKey:kHostAudio];
    if (_session.active) {
        // Sunshine reads this setting when a session starts.
        _session.active = NO;
        [_session whenStopped:^{ [self update]; }];
    }
    [self refresh];
}

- (NSURL *)moonlightURL {
    return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:kMoonlight];
}

- (void)switchToMoonlight {
    NSURL *url = self.moonlightURL;
    if (!url) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:kMoonlightSite]];
        return;
    }
    if (self.moonlightIsOpen) {
        [[NSRunningApplication runningApplicationsWithBundleIdentifier:kMoonlight].firstObject activateWithOptions:0];
        return;
    }
    // Stop our session first, then open the stream directly. Audio returns
    // when Moonlight quits.
    NSString *host = _session.pairing.name;
    _switching = YES;
    [self update];
    [_session whenStopped:^{
        NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
        if (host) {
            config.arguments = @[ @"stream", host, self->_session.runningApp ?: self->_session.appName ];
        }
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:config completionHandler:^(NSRunningApplication *app, NSError *error) {
            (void)app;
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_switching = NO;
                if (error) {
                    NSLog(@"Could not open Moonlight: %@", error.localizedDescription);
                }
                [self update];
            });
        }];
    }];
}

- (void)toggleLogin {
    SMAppService *service = SMAppService.mainAppService;
    NSError *error = nil;
    BOOL ok = service.status == SMAppServiceStatusEnabled ? [service unregisterAndReturnError:&error] : [service registerAndReturnError:&error];
    if (!ok) {
        NSLog(@"Could not change the login item: %@", error.localizedDescription);
    }
    [self refresh];
}

- (void)quit {
    [NSApp terminate:nil];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    // Leave the session cleanly, so Sunshine does not wait for a timeout.
    _session.active = NO;
    __block BOOL replied = NO;
    void (^reply)(void) = ^{
        if (!replied) {
            replied = YES;
            [app replyToApplicationShouldTerminate:YES];
        }
    };
    dispatch_async(dispatch_get_main_queue(), ^{ [self->_session whenStopped:reply]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), reply);
    return NSTerminateLater;
}
@end

int main(void) {
    @autoreleasepool {
        static AppDelegate *delegate;
        delegate = [AppDelegate new];
        NSApplication.sharedApplication.delegate = delegate;
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp run];
    }
}
