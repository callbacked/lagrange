#pragma once
#include <Limelight.h>
#include <stdint.h>

typedef struct {
    uint32_t gaps;     // Playback ran out of audio.
    uint32_t skips;    // Playback fell far behind and jumped forward.
    float bufferMs;    // Average audio waiting to play.
    float targetMs;    // What the buffer aims for.
    float peak;        // Highest sample since the last call.
} AudioStats;

// 0 adapts the buffer to the network. Any other value fixes it.
void audioSetBufferMs(int ms);
AudioStats audioGetStats(void);
extern AUDIO_RENDERER_CALLBACKS audioCallbacks;
