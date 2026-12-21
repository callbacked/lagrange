// Plays a tone through the real buffer and resampler over simulated networks.
#include "../src/audio.c"

#include <stdlib.h>

static int failures;

typedef struct {
    const char *name;
    double driftPpm;     // The PC's audio clock against ours.
    double jitterMs;     // Random delay for each packet.
    double stallEverySec, stallMs;  // The network stops, then delivers everything at once.
    uint32_t maxGaps;
    double maxBufferMs;  // The average delay that we accept.
} Network;

static void simulate(const Network *net) {
    enum { kPacketFrames = 240, kDeviceFrames = 128, kSeconds = 180 };
    const double packetSec = (double)kPacketFrames / RATE, step = 2 * M_PI * 440 / RATE;
    srand48(1);
    fixedTarget = 0;
    play.target = 0;
    resetPlayback();
    gaps = skips = 0;

    double nextArrival = packetSec, bufferSum = 0, worstClick = 0;
    double curve = 2 * sin(step / 2);
    curve *= curve;
    float last = 0, beforeLast = 0;
    long packets = 0, frames = 0, bufferCount = 0;
    for (double now = 0; now < (double)kSeconds; now += (double)kDeviceFrames / RATE) {
        while (nextArrival <= now) {
            float packet[2 * kPacketFrames];
            for (int i = 0; i < kPacketFrames; i++, frames++) {
                packet[2 * i] = packet[2 * i + 1] = 0.5f * (float)sin(fmod(step * (double)frames, 2 * M_PI));
            }
            writeFrames(packet, kPacketFrames);
            double sent = (double)++packets * packetSec * (1 + net->driftPpm * 1e-6);
            double delay = drand48() * net->jitterMs / 1000;
            if (net->stallEverySec > 0 && sent > net->stallEverySec) {
                delay += fmax(0, net->stallMs / 1000 - fmod(sent, net->stallEverySec));
            }
            nextArrival = fmax(sent + packetSec + delay, nextArrival);  // Packets stay in order.
        }
        float out[2 * kDeviceFrames];
        renderFrames(out, kDeviceFrames);
        for (int i = 0; i < kDeviceFrames; i++) {
            // A clean tone follows a fixed rule from sample to sample. A click breaks it.
            float x = out[2 * i];
            double error = fabs(x - 2 * (double)last + (double)beforeLast + curve * (double)last);
            if (now > 2) worstClick = fmax(worstClick, error);
            beforeLast = last;
            last = x;
        }
        if (play.playing) {
            bufferSum += play.average;
            bufferCount++;
        }
    }
    double bufferMs = bufferCount ? bufferSum / (double)bufferCount / (RATE / 1000.0) : 1e9;
    // A fade at a gap bends the wave a little. A hard cut would measure up to 0.5.
    bool ok = gaps <= net->maxGaps && bufferMs <= net->maxBufferMs && worstClick < (gaps ? 0.05 : 0.01);
    printf("%s  %-28s gaps %2u  buffer %4.1f ms  worst click %.4f\n", ok ? "ok  " : "FAIL", net->name, gaps, bufferMs, worstClick);
    failures += !ok;
}

// Plays a tone 0.3% fast, removes the tone from the result, and measures what is left.
static void checkResampler(double hz) {
    enum { kCount = 9000 };
    const double rate = 1.003, step = 2 * M_PI * hz / RATE;
    for (long i = 0; i < RING_FRAMES; i++) {
        ring[2 * i] = ring[2 * i + 1] = 0.5f * (float)sin(step * (double)i);
    }
    static double out[kCount];
    double ss = 0, cc = 0, sc = 0, so = 0, co = 0;
    for (int i = 0; i < kCount; i++) {
        double position = 100 + i * rate, s = sin(step * position), c = cos(step * position);
        float frame[2];
        sampleAt((uint64_t)position, position - floor(position), frame);
        out[i] = frame[0];
        ss += s * s, cc += c * c, sc += s * c, so += s * out[i], co += c * out[i];
    }
    double det = ss * cc - sc * sc, a = (so * cc - co * sc) / det, b = (co * ss - so * sc) / det, rest = 0;
    for (int i = 0; i < kCount; i++) {
        double position = 100 + i * rate, error = out[i] - a * sin(step * position) - b * cos(step * position);
        rest += error * error;
    }
    double noise = 10 * log10(rest / (double)kCount / 0.125), gain = 20 * log10(hypot(a, b) / 0.5);
    bool ok = noise < -80 && fabs(gain) < 0.1;
    printf("%s  resampler %5.0f Hz  gain %+.3f dB  noise %4.0f dB\n", ok ? "ok  " : "FAIL", hz, gain, noise);
    failures += !ok;
}

int main(void) {
    const Network networks[] = {
        {"perfect", 0, 0, 0, 0, 0, 15},
        {"PC clock slow", 200, 1, 0, 0, 0, 15},
        {"PC clock fast", -200, 1, 0, 0, 0, 15},
        {"jitter 8 ms", 50, 8, 0, 0, 0, 20},
        {"jitter 20 ms", 50, 20, 0, 0, 1, 35},
        {"40 ms stall every 5 s", 50, 5, 5, 40, 3, 60},
        {"150 ms stall every 20 s", 50, 5, 20, 150, 10, 90},
    };
    buildSinc();
    for (size_t i = 0; i < sizeof(networks) / sizeof(networks[0]); i++) {
        simulate(&networks[i]);
    }
    const double tones[] = {440, 1000, 5000, 10000, 15000};
    for (size_t i = 0; i < sizeof(tones) / sizeof(tones[0]); i++) {
        checkResampler(tones[i]);
    }
    printf("%d failures\n", failures);
    return failures != 0;
}
