// Phase 2 source adapter. Accept only the measured 48 kHz mono Motion layout.
// The consumer receives one 64-frame block of interleaved signed bytes at 3 kHz.
// It must copy the block before returning if it needs to retain it.
#pragma once
#include <math.h>
#include <stdint.h>

enum { MotionTaps = 257, MotionStride = 16, MotionFrames = 64 };
typedef struct {
    float filter[MotionTaps], history[MotionTaps];
    unsigned write, phase, frames;
    int8_t pcm[MotionFrames * 2];
} MotionConverter;

static inline void motionInit(MotionConverter *state) {
    *state = (MotionConverter){0};
    // Hann-windowed sinc, 1.2 kHz cutoff. Linear phase adds 128/48000 s.
    const double pi = acos(-1.0);
    double sum = 0;
    for (int i = 0; i < MotionTaps; i++) {
        int n = i - (MotionTaps - 1) / 2;
        double sinc = n ? sin(pi * 0.05 * n) / (pi * n) : 0.05;
        state->filter[i] = (float)(sinc * (0.5 + 0.5 * cos(pi * n / 128)));
        sum += state->filter[i];
    }
    for (int i = 0; i < MotionTaps; i++) state->filter[i] /= sum;
}

typedef void (*MotionConsumer)(void *, const int8_t *);
static inline void motionPush(MotionConverter *state, const float *samples, unsigned count,
                              MotionConsumer consume, void *context) {
    for (unsigned i = 0; i < count; ++i) {
        float input = samples[i];
        state->history[state->write] = isfinite(input) ? fminf(8, fmaxf(-8, input)) : 0;
        if (++state->write == MotionTaps) state->write = 0;
        if (++state->phase < MotionStride) continue;
        state->phase = 0;

        // The symmetric kernel works oldest-first. Split at the ring boundary.
        float value = 0;
        unsigned tap = 0;
        for (unsigned j = state->write; j < MotionTaps; ++j) value += state->history[j] * state->filter[tap++];
        for (unsigned j = 0; j < state->write; ++j) value += state->history[j] * state->filter[tap++];

        // Preserve small signals. Round off over-range peaks without wrapping.
        float magnitude = fabsf(value);
        if (magnitude > 0.75f) value = copysignf(1 - 0.0625f / (magnitude - 0.5f), value);
        int8_t level = (int8_t)lrintf(value * 127);
        state->pcm[2 * state->frames] = level;
        state->pcm[2 * state->frames + 1] = level;
        if (++state->frames == MotionFrames) {
            consume(context, state->pcm);
            state->frames = 0;
        }
    }
}
