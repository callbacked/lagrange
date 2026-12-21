#import "input.h"

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <IOKit/hidsystem/IOLLEvent.h>
#include <Limelight.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>

#define MAX_TEXT_BYTES 10000  // Windows types this one key at a time.
#define EXT 0x100  // Marks keys that need MODIFIER_EXTENDED.

// Windows key codes by Mac key position, so WASD stays in place on any layout.
static const uint16_t keyMap[128] = {
    [kVK_ANSI_A] = 'A', [kVK_ANSI_B] = 'B', [kVK_ANSI_C] = 'C', [kVK_ANSI_D] = 'D', [kVK_ANSI_E] = 'E',
    [kVK_ANSI_F] = 'F', [kVK_ANSI_G] = 'G', [kVK_ANSI_H] = 'H', [kVK_ANSI_I] = 'I', [kVK_ANSI_J] = 'J',
    [kVK_ANSI_K] = 'K', [kVK_ANSI_L] = 'L', [kVK_ANSI_M] = 'M', [kVK_ANSI_N] = 'N', [kVK_ANSI_O] = 'O',
    [kVK_ANSI_P] = 'P', [kVK_ANSI_Q] = 'Q', [kVK_ANSI_R] = 'R', [kVK_ANSI_S] = 'S', [kVK_ANSI_T] = 'T',
    [kVK_ANSI_U] = 'U', [kVK_ANSI_V] = 'V', [kVK_ANSI_W] = 'W', [kVK_ANSI_X] = 'X', [kVK_ANSI_Y] = 'Y',
    [kVK_ANSI_Z] = 'Z', [kVK_ANSI_0] = '0', [kVK_ANSI_1] = '1', [kVK_ANSI_2] = '2', [kVK_ANSI_3] = '3',
    [kVK_ANSI_4] = '4', [kVK_ANSI_5] = '5', [kVK_ANSI_6] = '6', [kVK_ANSI_7] = '7', [kVK_ANSI_8] = '8',
    [kVK_ANSI_9] = '9',
    [kVK_F1] = 0x70, [kVK_F2] = 0x71, [kVK_F3] = 0x72, [kVK_F4] = 0x73, [kVK_F5] = 0x74, [kVK_F6] = 0x75,
    [kVK_F7] = 0x76, [kVK_F8] = 0x77, [kVK_F9] = 0x78, [kVK_F10] = 0x79, [kVK_F11] = 0x7A, [kVK_F12] = 0x7B,
    [kVK_F13] = 0x2C | EXT, [kVK_F14] = 0x91, [kVK_F15] = 0x13,  // Print Screen, Scroll Lock, Pause.
    [kVK_F16] = 0x7F, [kVK_F17] = 0x80, [kVK_F18] = 0x81, [kVK_F19] = 0x82, [kVK_F20] = 0x83,
    [kVK_ANSI_Keypad0] = 0x60, [kVK_ANSI_Keypad1] = 0x61, [kVK_ANSI_Keypad2] = 0x62, [kVK_ANSI_Keypad3] = 0x63,
    [kVK_ANSI_Keypad4] = 0x64, [kVK_ANSI_Keypad5] = 0x65, [kVK_ANSI_Keypad6] = 0x66, [kVK_ANSI_Keypad7] = 0x67,
    [kVK_ANSI_Keypad8] = 0x68, [kVK_ANSI_Keypad9] = 0x69, [kVK_ANSI_KeypadMultiply] = 0x6A,
    [kVK_ANSI_KeypadPlus] = 0x6B, [kVK_ANSI_KeypadMinus] = 0x6D, [kVK_ANSI_KeypadDecimal] = 0x6E,
    [kVK_ANSI_KeypadDivide] = 0x6F | EXT, [kVK_ANSI_KeypadEnter] = 0x0D | EXT, [kVK_ANSI_KeypadClear] = 0x90,
    [kVK_Return] = 0x0D, [kVK_Tab] = 0x09, [kVK_Space] = 0x20, [kVK_Delete] = 0x08, [kVK_Escape] = 0x1B,
    [kVK_Help] = 0x2D | EXT, [kVK_ForwardDelete] = 0x2E | EXT, [kVK_Home] = 0x24 | EXT, [kVK_End] = 0x23 | EXT,
    [kVK_PageUp] = 0x21 | EXT, [kVK_PageDown] = 0x22 | EXT, [kVK_LeftArrow] = 0x25 | EXT,
    [kVK_UpArrow] = 0x26 | EXT, [kVK_RightArrow] = 0x27 | EXT, [kVK_DownArrow] = 0x28 | EXT,
    [kVK_ANSI_Semicolon] = 0xBA, [kVK_ANSI_Equal] = 0xBB, [kVK_ANSI_Comma] = 0xBC, [kVK_ANSI_Minus] = 0xBD,
    [kVK_ANSI_Period] = 0xBE, [kVK_ANSI_Slash] = 0xBF, [kVK_ANSI_Grave] = 0xC0, [kVK_ANSI_LeftBracket] = 0xDB,
    [kVK_ANSI_Backslash] = 0xDC, [kVK_ANSI_RightBracket] = 0xDD, [kVK_ANSI_Quote] = 0xDE,
    [kVK_ISO_Section] = 0xE2, [kVK_CapsLock] = 0x14,
    [kVK_Shift] = 0xA0, [kVK_RightShift] = 0xA1, [kVK_Control] = 0xA2, [kVK_RightControl] = 0xA3 | EXT,
    [kVK_Option] = 0xA4, [kVK_RightOption] = 0xA5 | EXT, [kVK_Command] = 0x5B | EXT, [kVK_RightCommand] = 0x5C | EXT,
};

// The lock protects everything below. LiStopConnection frees the input queue,
// so no event may reach the library after inputSetConnected(false) returns.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static bool started, connected, controlsPC;
static bool keysDown[128], buttonsDown[6];
static double moveX, moveY, scrollX, scrollY;  // Parts too small to send yet.
static CGPoint anchor;
static CFMachPortRef hotkeyTap, captureTap;
static _Atomic uint32_t mouseMoves;
static bool macCopiedLast;

static void sound(NSString *name) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[NSSound soundNamed:name] play]; });
}

static void sendKey(int key, bool down, CGEventFlags flags) {
    char modifiers = 0;
    if (flags & kCGEventFlagMaskShift) modifiers |= MODIFIER_SHIFT;
    if (flags & kCGEventFlagMaskControl) modifiers |= MODIFIER_CTRL;
    if (flags & kCGEventFlagMaskAlternate) modifiers |= MODIFIER_ALT;
    if (flags & kCGEventFlagMaskCommand) modifiers |= MODIFIER_META;
    if (keyMap[key] & EXT) modifiers |= MODIFIER_EXTENDED;
    LiSendKeyboardEvent2((short)(0x8000 | (keyMap[key] & 0xFF)), down ? KEY_ACTION_DOWN : KEY_ACTION_UP, modifiers, 0);
}

static void releaseEverything(void) {
    if (keysDown[kVK_Option] || keysDown[kVK_RightOption]) {
        // Windows opens a menu when Alt goes down and up alone, as it does with
        // the hotkey. F24 in between stops that, and nothing uses F24.
        LiSendKeyboardEvent2((short)0x8087, KEY_ACTION_DOWN, MODIFIER_ALT, 0);
        LiSendKeyboardEvent2((short)0x8087, KEY_ACTION_UP, MODIFIER_ALT, 0);
    }
    for (int key = 0; key < 128; key++) {
        if (keysDown[key]) {
            sendKey(key, false, 0);
            keysDown[key] = false;
        }
    }
    for (int button = 1; button < 6; button++) {
        if (buttonsDown[button]) {
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button);
            buttonsDown[button] = false;
        }
    }
}

// Notices new text on the Mac's clipboard, without reading it. A copy from before
// Lagrange opened does not count, so old text never appears on the PC by surprise.
// Call from the main thread, without the lock.
static void checkClipboard(void) {
    static NSInteger lastCount = -1;
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    NSInteger count = board.changeCount;
    if (count == lastCount) {
        return;
    }
    bool isNew = lastCount != -1 && [board availableTypeFromArray:@[ NSPasteboardTypeString ]];
    lastCount = count;
    if (isNew) {
        pthread_mutex_lock(&lock);
        macCopiedLast = true;
        pthread_mutex_unlock(&lock);
    }
}

// Call with the lock held.
static void setControl(bool toPC) {
    if (toPC == controlsPC) {
        return;
    }
    if (toPC && (!connected || IsSecureEventInputEnabled())) {
        sound(@"Basso");
        return;
    }
    controlsPC = toPC;
    moveX = moveY = scrollX = scrollY = 0;
    if (toPC) {
        CGEventRef now = CGEventCreate(NULL);
        anchor = CGEventGetLocation(now);
        CFRelease(now);
        dispatch_async(dispatch_get_main_queue(), ^{ checkClipboard(); });  // You may have just copied.
    } else {
        releaseEverything();
    }
    CGEventTapEnable(captureTap, toPC);
    // Keep the Mac's pointer still while the mouse moves on the PC.
    CGAssociateMouseAndMouseCursorPosition(!toPC);
    sound(toPC ? @"Tink" : @"Pop");
}

// This key with this modifier and no other.
static bool isShortcut(CGEventRef event, CGEventFlags modifier, int key) {
    CGEventFlags all = kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift | kCGEventFlagMaskCommand;
    return CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == key &&
           (CGEventGetFlags(event) & all) == modifier;
}

static bool modifierIsDown(int key, CGEventFlags flags) {
    switch (key) {
        case kVK_Shift: return flags & NX_DEVICELSHIFTKEYMASK;
        case kVK_RightShift: return flags & NX_DEVICERSHIFTKEYMASK;
        case kVK_Control: return flags & NX_DEVICELCTLKEYMASK;
        case kVK_RightControl: return flags & NX_DEVICERCTLKEYMASK;
        case kVK_Option: return flags & NX_DEVICELALTKEYMASK;
        case kVK_RightOption: return flags & NX_DEVICERALTKEYMASK;
        case kVK_Command: return flags & NX_DEVICELCMDKEYMASK;
        case kVK_RightCommand: return flags & NX_DEVICERCMDKEYMASK;
        default: return false;
    }
}

static short takeWhole(double *value) {
    double whole = fmax(-32767, fmin(32767, trunc(*value)));
    *value -= whole;
    return (short)whole;
}

// Returns true if the PC took the event. A release goes to the Mac if the press
// happened there, so neither side ends up with a stuck key.
static bool handleKey(int key, bool down, bool repeat, CGEventFlags flags) {
    if (key < 0 || key > 127 || !keyMap[key]) {
        return down;
    }
    if (down) {
        if (!repeat && !keysDown[key]) {
            keysDown[key] = true;
            sendKey(key, true, flags);
        }
        return true;
    }
    if (!keysDown[key]) {
        return false;
    }
    keysDown[key] = false;
    sendKey(key, false, flags);
    return true;
}

static bool handleButton(int number, bool down) {
    static const int map[] = {BUTTON_LEFT, BUTTON_RIGHT, BUTTON_MIDDLE, BUTTON_X1, BUTTON_X2};
    if (number < 0 || number > 4) {
        return down;
    }
    int button = map[number];
    if (!down && !buttonsDown[button]) {
        return false;
    }
    buttonsDown[button] = down;
    LiSendMouseButtonEvent(down ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, button);
    return true;
}

static void handleScroll(CGEventRef event) {
    double x, y;
    if (CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous)) {
        // Trackpad: 40 points equal one wheel step.
        y = CGEventGetDoubleValueField(event, kCGScrollWheelEventPointDeltaAxis1) * 3;
        x = CGEventGetDoubleValueField(event, kCGScrollWheelEventPointDeltaAxis2) * 3;
    } else {
        // Wheel: always send one full step. Games ignore smaller ones.
        int64_t dy = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1);
        int64_t dx = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2);
        y = dy > 0 ? 120 : dy < 0 ? -120 : 0;
        x = dx > 0 ? 120 : dx < 0 ? -120 : 0;
    }
    // Undo the Mac's natural scrolling, so the PC sees the real wheel direction.
    if ([NSEvent eventWithCGEvent:event].directionInvertedFromDevice) {
        x = -x;
        y = -y;
    }
    scrollX -= x;  // Positive means left on the Mac and right on Windows.
    scrollY += y;
    LiSendHighResScrollEvent(takeWhole(&scrollY));
    LiSendHighResHScrollEvent(takeWhole(&scrollX));
}

static void handleMove(CGEventRef event) {
    // These values have no Mac pointer acceleration, so aim stays consistent.
    moveX += CGEventGetDoubleValueField(event, kCGEventUnacceleratedPointerMovementX);
    moveY += CGEventGetDoubleValueField(event, kCGEventUnacceleratedPointerMovementY);
    short x = takeWhole(&moveX), y = takeWhole(&moveY);
    LiSendMouseMoveEvent(x, y);
    atomic_fetch_add_explicit(&mouseMoves, 1, memory_order_relaxed);

    CGPoint at = CGEventGetLocation(event);
    if (fabs(at.x - anchor.x) > 2 || fabs(at.y - anchor.y) > 2) {
        CGWarpMouseCursorPosition(anchor);
    }
}

// Returns true if the Mac must not see the event.
static bool handleEvent(CGEventType type, CGEventRef event) {
    int key = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    int button = (int)CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
    CGEventFlags flags = CGEventGetFlags(event);
    switch (type) {
        case kCGEventKeyDown:
            if (isShortcut(event, kCGEventFlagMaskAlternate, kVK_ANSI_Grave)) {
                if (!CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat)) {
                    setControl(!controlsPC);
                }
                return true;
            }
            if (controlsPC && (isShortcut(event, kCGEventFlagMaskControl, kVK_ANSI_C) ||
                               isShortcut(event, kCGEventFlagMaskControl, kVK_ANSI_X))) {
                macCopiedLast = false;
            }
            if (controlsPC && (isShortcut(event, kCGEventFlagMaskAlternate, kVK_ANSI_V) ||
                               (macCopiedLast && isShortcut(event, kCGEventFlagMaskControl, kVK_ANSI_V)))) {
                if (!CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat)) {
                    dispatch_async(dispatch_get_main_queue(), ^{ inputTypeClipboard(); });
                }
                return true;
            }
            return controlsPC && handleKey(key, true, CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat), flags);
        case kCGEventKeyUp:
            return controlsPC && handleKey(key, false, false, flags);
        case kCGEventFlagsChanged:
            if (!controlsPC) {
                return false;
            }
            if (key == kVK_CapsLock) {
                // The Mac reports one event per press. Windows needs down and up.
                sendKey(key, true, flags);
                sendKey(key, false, flags);
                return true;
            }
            return handleKey(key, modifierIsDown(key, flags), false, flags);
        case kCGEventLeftMouseDown:
        case kCGEventRightMouseDown:
        case kCGEventOtherMouseDown:
            return controlsPC && handleButton(button, true);
        case kCGEventLeftMouseUp:
        case kCGEventRightMouseUp:
        case kCGEventOtherMouseUp:
            return controlsPC && handleButton(button, false);
        case kCGEventMouseMoved:
        case kCGEventLeftMouseDragged:
        case kCGEventRightMouseDragged:
        case kCGEventOtherMouseDragged:
            if (controlsPC) {
                handleMove(event);
            }
            return controlsPC;
        case kCGEventScrollWheel:
            if (controlsPC) {
                handleScroll(event);
            }
            return controlsPC;
        default:
            return false;
    }
}

static CGEventRef onEvent(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
    (void)proxy; (void)ctx;
    @autoreleasepool {
        pthread_mutex_lock(&lock);
        bool taken = false;
        if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
            CGEventTapEnable(hotkeyTap, true);
            // Never disable a tap here. That sends this same event again, forever.
            if (controlsPC) {
                CGEventTapEnable(captureTap, true);
            }
        } else {
            taken = handleEvent(type, event);
        }
        pthread_mutex_unlock(&lock);
        return taken ? NULL : event;
    }
}

static CFMachPortRef makeTap(CGEventMask mask) {
    // The HID tap also catches system shortcuts such as Command+Tab.
    return CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, onEvent, NULL);
}

static bool installTaps(void) {
    if (hotkeyTap) {
        return true;
    }
    if (!AXIsProcessTrusted()) {
        return false;
    }
    // While the Mac has control, only key presses pass through this process.
    CFMachPortRef hotkey = makeTap(CGEventMaskBit(kCGEventKeyDown));
    CFMachPortRef capture = makeTap(
        CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp) | CGEventMaskBit(kCGEventFlagsChanged) |
        CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventLeftMouseUp) |
        CGEventMaskBit(kCGEventRightMouseDown) | CGEventMaskBit(kCGEventRightMouseUp) |
        CGEventMaskBit(kCGEventOtherMouseDown) | CGEventMaskBit(kCGEventOtherMouseUp) |
        CGEventMaskBit(kCGEventMouseMoved) | CGEventMaskBit(kCGEventLeftMouseDragged) |
        CGEventMaskBit(kCGEventRightMouseDragged) | CGEventMaskBit(kCGEventOtherMouseDragged) |
        CGEventMaskBit(kCGEventScrollWheel));
    if (!hotkey || !capture) {
        if (hotkey) CFRelease(hotkey);
        if (capture) CFRelease(capture);
        return false;
    }
    CGEventTapEnable(capture, false);

    pthread_mutex_lock(&lock);
    hotkeyTap = hotkey;
    captureTap = capture;
    pthread_mutex_unlock(&lock);

    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        for (id tap in @[ (__bridge id)hotkey, (__bridge id)capture ]) {
            CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, (__bridge CFMachPortRef)tap, 0);
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
            CFRelease(source);
        }
        CFRunLoopRun();
    }];
    thread.name = @"input";
    thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [thread start];
    return true;
}

bool inputStart(void) {
    started = true;
    if (installTaps()) {
        return true;
    }
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{(__bridge id)kAXTrustedCheckOptionPrompt : @YES});
    return false;
}

void inputToggle(void) {
    pthread_mutex_lock(&lock);
    setControl(!controlsPC);
    pthread_mutex_unlock(&lock);
}

// Prepares clipboard text for typing. Windows needs one line break per line, and a
// break at the end would run a command or submit a password too early.
static NSData *typeableText(NSString *text) {
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return data.length > 0 && data.length <= MAX_TEXT_BYTES ? data : nil;
}

bool inputTypeClipboard(void) {
    // The text can be a password. Never log it.
    NSData *text = typeableText([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString]);
    pthread_mutex_lock(&lock);
    bool sent = false;
    if (text && connected) {
        bool held[128];
        memcpy(held, keysDown, sizeof(held));
        releaseEverything();  // A held Ctrl or Alt would turn the letters into shortcuts.
        sent = LiSendUtf8TextEvent(text.bytes, (unsigned int)text.length) == 0;
        // Press Ctrl again if you still hold it, so the next shortcut works.
        for (int i = 0; i < 2; i++) {
            const int key = (const int[]){kVK_Control, kVK_RightControl}[i];
            if (held[key] && CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, (CGKeyCode)key)) {
                keysDown[key] = true;
                sendKey(key, true, kCGEventFlagMaskControl);
            }
        }
    }
    pthread_mutex_unlock(&lock);
    if (!sent) {
        sound(@"Basso");
    }
    return sent;
}

void inputSetConnected(bool now) {
    pthread_mutex_lock(&lock);
    if (!now) {
        setControl(false);
    }
    connected = now;
    pthread_mutex_unlock(&lock);
}

void inputTick(void) {
    checkClipboard();
    // Finish setup once the permission exists. Never ask from here.
    if (!started && !AXIsProcessTrusted()) {
        return;
    }
    if (!installTaps()) {
        return;
    }
    // macOS hides key presses from us while a password field is active, so the
    // hotkey stops working. Give control back before the user gets stuck.
    if (IsSecureEventInputEnabled()) {
        pthread_mutex_lock(&lock);
        setControl(false);
        pthread_mutex_unlock(&lock);
    }
}

InputStats inputGetStats(void) {
    pthread_mutex_lock(&lock);
    InputStats stats = {.ready = hotkeyTap != NULL, .controlsPC = controlsPC};
    pthread_mutex_unlock(&lock);
    stats.mouseMoves = atomic_exchange(&mouseMoves, 0);
    return stats;
}
