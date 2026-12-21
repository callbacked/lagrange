// Feeds fake events to the input code and checks what it would send to the PC.
#import "../src/input.m"

static NSMutableString *sent;
static int failures;

// These replace the library's send functions.
int LiSendKeyboardEvent2(short key, char action, char modifiers, char flags) {
    (void)flags;
    [sent appendFormat:@"%@%02x/%x ", action == KEY_ACTION_DOWN ? @"+" : @"-", key & 0xFF, modifiers];
    return 0;
}
int LiSendMouseButtonEvent(char action, int button) {
    [sent appendFormat:@"%@b%d ", action == BUTTON_ACTION_PRESS ? @"+" : @"-", button];
    return 0;
}
int LiSendMouseMoveEvent(short x, short y) {
    if (x || y) [sent appendFormat:@"m%d,%d ", x, y];
    return 0;
}
int LiSendHighResScrollEvent(short amount) {
    if (amount) [sent appendFormat:@"s%d ", amount];
    return 0;
}
int LiSendHighResHScrollEvent(short amount) {
    if (amount) [sent appendFormat:@"h%d ", amount];
    return 0;
}

int LiSendUtf8TextEvent(const char *text, unsigned int length) {
    [sent appendFormat:@"\"%.*s\" ", (int)length, text];
    return 0;
}

static void check(const char *name, bool ok) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", name);
    failures += !ok;
}

// taken: the Mac does not see the event. wanted: what goes to the PC.
static void expect(const char *name, bool taken, bool wantTaken, NSString *wanted) {
    bool ok = taken == wantTaken && [sent isEqual:wanted];
    check(name, ok);
    if (!ok) printf("      taken %d, sent \"%s\"\n", taken, sent.UTF8String);
    [sent setString:@""];
}

static bool post(CGEventRef event, CGEventType type) {
    bool taken = handleEvent(type, event);
    CFRelease(event);
    return taken;
}
static bool key(CGKeyCode code, bool down, CGEventFlags flags, bool repeat) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, down);
    CGEventSetFlags(event, flags);
    CGEventSetIntegerValueField(event, kCGKeyboardEventAutorepeat, repeat);
    return post(event, down ? kCGEventKeyDown : kCGEventKeyUp);
}
static bool modifier(CGKeyCode code, CGEventFlags flags) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventSetType(event, kCGEventFlagsChanged);
    CGEventSetFlags(event, flags);
    return post(event, kCGEventFlagsChanged);
}
static bool button(CGEventType type, CGMouseButton which) {
    return post(CGEventCreateMouseEvent(NULL, type, anchor, which), type);
}
static bool move(double x, double y) {
    CGEventRef event = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, anchor, 0);
    CGEventSetDoubleValueField(event, kCGEventUnacceleratedPointerMovementX, x);
    CGEventSetDoubleValueField(event, kCGEventUnacceleratedPointerMovementY, y);
    return post(event, kCGEventMouseMoved);
}
static bool wheel(int lines) {
    return post(CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, lines), kCGEventScrollWheel);
}
static bool matchesOption(CGKeyCode code, CGEventFlags flags) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventSetFlags(event, flags);
    bool result = isShortcut(event, kCGEventFlagMaskAlternate, code);
    CFRelease(event);
    return result;
}

int main(void) {
    @autoreleasepool {
        sent = [NSMutableString string];
        expect("while the Mac has control, keys pass through", key(kVK_ANSI_W, true, 0, false), false, @"");
        expect("while the Mac has control, clicks pass through", button(kCGEventLeftMouseDown, 0), false, @"");

        // Set the state directly. The real switch would freeze this Mac's pointer.
        connected = controlsPC = true;
        CGEventRef now = CGEventCreate(NULL);
        anchor = CGEventGetLocation(now);
        CFRelease(now);
        CGEventFlags shift = kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK;

        expect("W down", key(kVK_ANSI_W, true, 0, false), true, @"+57/0 ");
        expect("a repeat is not sent", key(kVK_ANSI_W, true, 0, true), true, @"");
        expect("Shift down", modifier(kVK_Shift, shift), true, @"+a0/1 ");
        expect("W up with Shift", key(kVK_ANSI_W, false, shift, false), true, @"-57/1 ");
        expect("Shift up", modifier(kVK_Shift, 0), true, @"-a0/0 ");
        expect("the Mac sees the release of a key pressed on the Mac", modifier(kVK_Control, 0), false, @"");
        expect("Caps Lock", modifier(kVK_CapsLock, kCGEventFlagMaskAlphaShift), true, @"+14/0 -14/0 ");
        expect("an arrow", key(kVK_UpArrow, true, 0, false), true, @"+26/10 ");
        expect("a small mouse move", move(1, -1), true, @"m1,-1 ");
        expect("a fast mouse move", move(-120, 45), true, @"m-120,45 ");
        expect("left button", button(kCGEventLeftMouseDown, 0), true, @"+b1 ");
        expect("right button", button(kCGEventRightMouseDown, 1), true, @"+b3 ");
        expect("side button down", button(kCGEventOtherMouseDown, 3), true, @"+b4 ");
        expect("side button up", button(kCGEventOtherMouseUp, 3), true, @"-b4 ");
        expect("one wheel step", wheel(1), true, @"s120 ");
        expect("a fast wheel sends one step", wheel(-7), true, @"s-120 ");

        releaseEverything();
        expect("held keys and buttons are released", true, true, @"-26/10 -b1 -b3 ");
        modifier(kVK_Option, kCGEventFlagMaskAlternate | NX_DEVICELALTKEYMASK);
        [sent setString:@""];
        releaseEverything();
        expect("releasing Alt opens no menu", true, true, @"+87/4 -87/4 -a4/0 ");

        double value = 1.6;
        short first = takeWhole(&value);
        value += 0.6;
        short second = takeWhole(&value);
        check("fractions of a move add up", first == 1 && second == 1 && value < 0.3);
        check("Option+` is the hotkey", matchesOption(kVK_ANSI_Grave, kCGEventFlagMaskAlternate));
        check("` is not the hotkey", !matchesOption(kVK_ANSI_Grave, 0));
        check("Option+Shift+` is not the hotkey", !matchesOption(kVK_ANSI_Grave, kCGEventFlagMaskAlternate | kCGEventFlagMaskShift));

        // These use sample text. The test never reads the real clipboard.
        check("line breaks become single, and the last one goes", [typeableText(@"one\r\ntwo\rthree\n\n") isEqual:[@"one\ntwo\nthree" dataUsingEncoding:NSUTF8StringEncoding]]);
        check("spaces in a password stay", typeableText(@" a b ").length == 5);
        check("accents and emoji survive", [typeableText(@"é🙂") isEqual:[@"é🙂" dataUsingEncoding:NSUTF8StringEncoding]]);
        check("no text sends nothing", !typeableText(nil) && !typeableText(@"") && !typeableText(@"\n"));
        check("huge text sends nothing", !typeableText([@"" stringByPaddingToLength:MAX_TEXT_BYTES + 1 withString:@"x" startingAtIndex:0]));

        // The last copy wins. The paste itself runs later on the main queue, which this test never runs.
        CGEventFlags ctrl = kCGEventFlagMaskControl | NX_DEVICELCTLKEYMASK;
        macCopiedLast = false;
        expect("Ctrl+V is the PC's own by default", key(kVK_ANSI_V, true, ctrl, false), true, @"+56/2 ");
        expect("Ctrl+V up", key(kVK_ANSI_V, false, ctrl, false), true, @"-56/2 ");
        macCopiedLast = true;
        expect("after a Mac copy, Ctrl+V does not reach the PC", key(kVK_ANSI_V, true, ctrl, false), true, @"");
        expect("plain V still types", key(kVK_ANSI_V, true, 0, false), true, @"+56/0 ");
        key(kVK_ANSI_V, false, 0, false);
        [sent setString:@""];
        expect("Ctrl+C reaches the PC", key(kVK_ANSI_C, true, ctrl, false), true, @"+43/2 ");
        key(kVK_ANSI_C, false, ctrl, false);
        [sent setString:@""];
        expect("after a PC copy, Ctrl+V is the PC's own", key(kVK_ANSI_V, true, ctrl, false), true, @"+56/2 ");

        printf("%d failures\n", failures);
        return failures != 0;
    }
}
