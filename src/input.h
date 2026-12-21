#pragma once
#include <stdbool.h>
#include <stdint.h>

// Sends this Mac's keyboard and mouse to the PC while the user wants it.
// Option+` (the key above Tab) switches control between the Mac and the PC.
//
// While the PC has control, the last copy wins. If you copied text on the Mac last,
// Ctrl+V types it on the PC. After Ctrl+C or Ctrl+X on the PC, Ctrl+V is the PC's own.
// Option+V always types the Mac's text.

typedef struct {
    bool ready;         // The hotkey works.
    bool controlsPC;
    uint32_t mouseMoves;  // Since the last call.
} InputStats;

// Turns the hotkey on. If the Accessibility permission is missing, this asks for
// it and returns false.
bool inputStart(void);
// Does the same as the hotkey.
void inputToggle(void);
// Types the clipboard's text on the PC. Call from the main thread. Returns false if
// it sent nothing: no connection, no text, or too much text.
bool inputTypeClipboard(void);
// Call with false before the connection stops. This returns control to the Mac.
void inputSetConnected(bool connected);
// Call once per second. It finishes setup after the user grants permission.
void inputTick(void);
InputStats inputGetStats(void);
