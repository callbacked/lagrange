// Opus decoder, adaptive jitter buffer, and Core Audio output.
//
// The library's receive thread decodes into a lock-free ring buffer. The render
// callback reads it through a resampler. It plays up to 0.4% faster or slower to
// hold the buffer at its target, which also absorbs clock drift between the PC
// and the Mac. The target follows the worst network delay of the last 30 seconds.
#include "audio.h"

#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include <math.h>
#include <opus_multistream.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#define CHANNELS 2
#define RATE 48000
#define MS(x) ((x) * (RATE / 1000))
#define RING_FRAMES 32768  // Power of two, about 680 ms.
#define RING_MASK (RING_FRAMES - 1)
#define MAX_DECODE_FRAMES 5760  // Longest Opus packet: 120 ms.
#define DEVICE_FRAMES 128       // 2.7 ms per device read.

#define TAPS 32
#define PHASES 256
#define BEFORE (TAPS / 2 - 1)  // Frames the resampler reads before its position.
#define AFTER (TAPS / 2 + 1)   // Frames it needs after its position.

#define MIN_TARGET MS(8)
#define MAX_TARGET MS(80)
#define START_TARGET MS(25)
#define SAFETY MS(3)
#define MAX_STRETCH 0.004
#define HISTORY 30             // Seconds of network delay to remember.
#define MAX_LATE MS(250)       // Longer stalls are outages. Do not learn from them.
#define FADE MS(5)

static float ring[RING_FRAMES * CHANNELS];
static float sinc[PHASES + 1][TAPS];
static _Atomic uint64_t writePos, readPos;
static _Atomic uint32_t gaps, skips, peakBits, bufferNow, targetNow;
static int fixedTarget;

// Only the render callback uses this state.
static struct {
    uint64_t pos;
    double frac;
    bool playing;
    double average;          // Smoothed buffer level, in frames.
    double target;
    uint32_t late;           // Frames since playback ran out.
    double depth[HISTORY];   // Per second: how far the level fell below average.
    uint32_t second, secondFrames;
    uint64_t fadeFrom;       // Old position during a skip.
    uint32_t fadeLeft;       // Crossfade frames left after a skip.
    uint32_t fadeIn;         // Fade-in frames left after a gap.
    float last[CHANNELS];
} play;

static OpusMSDecoder *decoder;
static int samplesPerFrame;
static AudioUnit unit;

void audioSetBufferMs(int ms) {
    fixedTarget = MS(ms);
}

static double bessel(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 40; k++) {
        term *= (x / (2 * k)) * (x / (2 * k));
        sum += term;
    }
    return sum;
}

static void buildSinc(void) {
    for (int p = 0; p <= PHASES; p++) {
        double sum = 0, row[TAPS];
        for (int i = 0; i < TAPS; i++) {
            double x = i - BEFORE - (double)p / PHASES, w = x / (TAPS / 2);
            double window = fabs(w) < 1 ? bessel(8 * sqrt(1 - w * w)) / bessel(8) : 0;
            row[i] = window * (fabs(x) < 1e-9 ? 1 : sin(M_PI * x) / (M_PI * x));
            sum += row[i];
        }
        for (int i = 0; i < TAPS; i++) {
            sinc[p][i] = (float)(row[i] / sum);
        }
    }
}

static void sampleAt(uint64_t pos, double frac, float out[CHANNELS]) {
    double phase = frac * PHASES;
    int p = (int)phase;
    float blend = (float)(phase - p), left = 0, right = 0;
    for (int i = 0; i < TAPS; i++) {
        const float *in = ring + ((pos - BEFORE + (uint64_t)i) & RING_MASK) * CHANNELS;
        float k = sinc[p][i] + (sinc[p + 1][i] - sinc[p][i]) * blend;
        left += in[0] * k;
        right += in[1] * k;
    }
    out[0] = left;
    out[1] = right;
}

static void resetPlayback(void) {
    double target = play.target;  // Keep what we learned across reconnects.
    memset(&play, 0, sizeof(play));
    play.target = fixedTarget ? fixedTarget : target > 0 ? target : START_TARGET;
    play.pos = TAPS;
    memset(ring, 0, sizeof(ring));
    atomic_store(&readPos, TAPS);
    atomic_store(&writePos, TAPS);
}

static void learnDepth(double depth) {
    double *slot = &play.depth[play.second % HISTORY];
    if (depth > *slot) {
        *slot = depth;
    }
    if (!fixedTarget && depth + SAFETY > play.target) {
        play.target = fmin(depth + SAFETY, MAX_TARGET);
    }
}

static void advanceClock(uint32_t frames) {
    play.secondFrames += frames;
    if (play.secondFrames < RATE) {
        return;
    }
    play.secondFrames -= RATE;
    double worst = 0;
    for (int i = 0; i < HISTORY; i++) {
        worst = fmax(worst, play.depth[i]);
    }
    // Lower the target slowly, after the network stays calm for a while.
    if (!fixedTarget && play.second >= HISTORY / 3) {
        double wanted = fmax(worst + SAFETY, MIN_TARGET);
        if (wanted < play.target) {
            play.target = fmax(wanted, play.target - MS(1));
        }
    }
    play.second++;
    play.depth[play.second % HISTORY] = 0;
}

static void renderFrames(float *dst, uint32_t frames) {
    uint64_t w = atomic_load_explicit(&writePos, memory_order_acquire);
    double level = (double)(w - play.pos);
    double target = fmax(play.target, frames + AFTER + SAFETY);

    if (!play.playing) {
        // Learn how late the audio was when it finally arrives.
        if (play.late && level > frames + AFTER) {
            if (play.late < MAX_LATE) {
                learnDepth(play.average + play.late);
                target = fmax(play.target, target);
            }
            play.late = 0;
        }
        if (level >= target) {
            play.pos = w - (uint64_t)target;
            play.frac = 0;
            play.average = level = target;
            play.fadeIn = FADE;
            play.playing = true;
        }
    }

    double rate = 1;
    if (play.playing) {
        play.average += (level - play.average) * frames / (RATE * 0.5);
        if (play.average > target + MS(60)) {
            play.fadeFrom = play.pos;
            play.fadeLeft = FADE;
            play.pos = w - (uint64_t)target;
            play.average = level = target;
            atomic_fetch_add_explicit(&skips, 1, memory_order_relaxed);
        }
        double error = (play.average - target) / MS(5);
        rate += MAX_STRETCH * fmax(-1, fmin(1, error));
        learnDepth(play.average - (level - frames * rate - AFTER));
    } else if (atomic_load_explicit(&gaps, memory_order_relaxed) || play.late) {
        play.late += frames;
    }

    for (uint32_t i = 0; i < frames; i++, dst += CHANNELS) {
        if (play.playing && play.pos + AFTER > w) {
            play.playing = false;
            play.late = frames - i;
            atomic_fetch_add_explicit(&gaps, 1, memory_order_relaxed);
        }
        if (!play.playing) {
            // Fade out from the last sample. A hard stop would click.
            for (int c = 0; c < CHANNELS; c++) {
                dst[c] = play.last[c] *= 0.98f;
            }
            continue;
        }
        sampleAt(play.pos, play.frac, dst);
        if (play.fadeLeft) {
            float old[CHANNELS], mix = (float)play.fadeLeft-- / FADE;
            sampleAt(play.fadeFrom++, play.frac, old);
            dst[0] += (old[0] - dst[0]) * mix;
            dst[1] += (old[1] - dst[1]) * mix;
        }
        if (play.fadeIn) {
            float gain = 1 - (float)play.fadeIn-- / FADE;
            dst[0] *= gain;
            dst[1] *= gain;
        }
        play.last[0] = dst[0];
        play.last[1] = dst[1];
        play.frac += rate;
        uint64_t whole = (uint64_t)play.frac;
        play.pos += whole;
        play.frac -= (double)whole;
    }

    advanceClock(frames);
    atomic_store_explicit(&readPos, play.fadeLeft ? play.fadeFrom : play.pos, memory_order_release);
    atomic_store_explicit(&bufferNow, (uint32_t)play.average, memory_order_relaxed);
    atomic_store_explicit(&targetNow, (uint32_t)target, memory_order_relaxed);
}

static OSStatus render(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                       UInt32 bus, UInt32 frames, AudioBufferList *out) {
    (void)ctx; (void)flags; (void)ts; (void)bus;
    renderFrames(out->mBuffers[0].mData, frames);
    return noErr;
}

static void useSmallDeviceBuffer(void *ctx, AudioUnit au, AudioUnitPropertyID prop,
                                 AudioUnitScope scope, AudioUnitElement element) {
    (void)ctx; (void)prop; (void)scope; (void)element;
    UInt32 frames = DEVICE_FRAMES;
    AudioUnitSetProperty(au, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, sizeof(frames));
}

static void cleanup(void) {
    if (unit) {
        AudioOutputUnitStop(unit);
        AudioUnitUninitialize(unit);
        AudioComponentInstanceDispose(unit);
        unit = NULL;
    }
    if (decoder) {
        opus_multistream_decoder_destroy(decoder);
        decoder = NULL;
    }
}

static int init(int audioConfiguration, const POPUS_MULTISTREAM_CONFIGURATION cfg, void *ctx, int flags) {
    (void)audioConfiguration; (void)ctx; (void)flags;
    if (cfg->channelCount != CHANNELS || cfg->sampleRate != RATE) {
        fprintf(stderr, "Unsupported audio format: %d channels, %d Hz\n", cfg->channelCount, cfg->sampleRate);
        return -1;
    }

    int err;
    samplesPerFrame = cfg->samplesPerFrame;
    decoder = opus_multistream_decoder_create(cfg->sampleRate, cfg->channelCount, cfg->streams,
                                              cfg->coupledStreams, cfg->mapping, &err);
    if (!decoder) {
        fprintf(stderr, "Opus decoder failed: %s\n", opus_strerror(err));
        return -1;
    }
    buildSinc();
    resetPlayback();
    atomic_store(&gaps, 0);  // Count per connection.
    atomic_store(&skips, 0);

    // The default output unit follows the system when the output device changes.
    AudioComponentDescription desc = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_DefaultOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioStreamBasicDescription format = {
        .mSampleRate = RATE,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = CHANNELS * sizeof(float),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = CHANNELS * sizeof(float),
        .mChannelsPerFrame = CHANNELS,
        .mBitsPerChannel = 32,
    };
    AURenderCallbackStruct callback = {.inputProc = render};
    AudioComponent component = AudioComponentFindNext(NULL, &desc);
    OSStatus status = component ? AudioComponentInstanceNew(component, &unit) : -1;
    if (status == noErr) {
        status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof(format));
    }
    if (status == noErr) {
        status = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof(callback));
    }
    if (status == noErr) {
        status = AudioUnitInitialize(unit);
    }
    if (status == noErr) {
        // A small device buffer cuts latency. Set it again when the device changes.
        AudioUnitAddPropertyListener(unit, kAudioOutputUnitProperty_CurrentDevice, useSmallDeviceBuffer, NULL);
        useSmallDeviceBuffer(NULL, unit, 0, 0, 0);
        status = AudioOutputUnitStart(unit);
    }
    if (status != noErr) {
        fprintf(stderr, "Core Audio failed: %d\n", (int)status);
        cleanup();
        return -1;
    }
    return 0;
}

static void writeFrames(const float *pcm, uint32_t frames) {
    uint64_t w = atomic_load_explicit(&writePos, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&readPos, memory_order_acquire);
    if (w - r + frames + TAPS > RING_FRAMES) {
        return;  // The output device stopped. Drop audio until it resumes.
    }
    uint32_t start = (uint32_t)(w & RING_MASK);
    uint32_t first = RING_FRAMES - start < frames ? RING_FRAMES - start : frames;
    memcpy(ring + start * CHANNELS, pcm, first * CHANNELS * sizeof(float));
    memcpy(ring, pcm + first * CHANNELS, (frames - first) * CHANNELS * sizeof(float));
    atomic_store_explicit(&writePos, w + frames, memory_order_release);
}

static void decodeAndPlay(char *data, int length) {
    static _Thread_local bool boosted;
    if (!boosted) {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        boosted = true;
    }

    static float pcm[MAX_DECODE_FRAMES * CHANNELS];
    // A lost packet arrives as NULL. Opus then conceals exactly one packet.
    int capacity = data ? MAX_DECODE_FRAMES : samplesPerFrame;
    int frames = opus_multistream_decode_float(decoder, (const unsigned char *)data, length, pcm, capacity, 0);
    if (frames <= 0) {
        return;
    }

    float peak = 0;
    for (int i = 0; i < frames * CHANNELS; i++) {
        peak = fmaxf(peak, fabsf(pcm[i]));
    }
    // For non-negative floats, the bit patterns sort in the same order as the values.
    uint32_t bits, old = atomic_load_explicit(&peakBits, memory_order_relaxed);
    memcpy(&bits, &peak, sizeof(bits));
    while (bits > old && !atomic_compare_exchange_weak(&peakBits, &old, bits)) {}

    writeFrames(pcm, (uint32_t)frames);
}

AudioStats audioGetStats(void) {
    AudioStats stats = {
        .gaps = atomic_load(&gaps),
        .skips = atomic_load(&skips),
        .bufferMs = (float)atomic_load(&bufferNow) / (RATE / 1000.0f),
        .targetMs = (float)atomic_load(&targetNow) / (RATE / 1000.0f),
    };
    uint32_t bits = atomic_exchange(&peakBits, 0);
    memcpy(&stats.peak, &bits, sizeof(bits));
    return stats;
}

AUDIO_RENDERER_CALLBACKS audioCallbacks = {
    .init = init,
    .cleanup = cleanup,
    .decodeAndPlaySample = decodeAndPlay,
    // Decode on the receive thread. One less handoff means less delay.
    .capabilities = CAPABILITY_DIRECT_SUBMIT,
};
