// cc -std=c11 -Wall -Wextra -Werror Tests/Haptics/pcm.c -lm -o /tmp/test-pcm && /tmp/test-pcm
#include "../../PlayTools/Haptics/EndfieldPCM.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

enum { Length = 48000 };
typedef struct { int8_t bytes[6000]; unsigned used; } Output;
static void collect(void *context, const int8_t *stereo) {
    Output *out = context;
    for (unsigned i = 0; i < MotionFrames; ++i) assert(stereo[2*i] == stereo[2*i+1]);
    assert(out->used + 2 * MotionFrames <= sizeof(out->bytes));
    memcpy(out->bytes + out->used, stereo, 2 * MotionFrames);
    out->used += 2 * MotionFrames;
}

static Output convert(const float *data, unsigned chunk) {
    MotionConverter state;
    motionInit(&state);
    Output out = {0};
    for (unsigned i = 0; i < Length; i += chunk) {
        motionPush(&state, data + i, chunk < Length - i ? chunk : Length - i, collect, &out);
    }
    assert(out.used == 46 * 128 && state.frames == 56 && state.phase == 0);
    return out;
}

int main(void) {
    static float data[Length];
    data[20] = NAN;
    data[100] = INFINITY;
    Output silence = convert(data, 512);
    for (unsigned i = 0; i < silence.used; i++) assert(!silence.bytes[i]);
    for (unsigned i = 0; i < Length; i++) data[i] = 0.5 * sin(2 * acos(-1) * 150 * i / Length);
    Output tone = convert(data, 512), split = convert(data, 73);
    assert(memcmp(tone.bytes, split.bytes, tone.used) == 0);
    double error = 0;
    for (unsigned i = 64; i < tone.used / 2; i++) {
        double ideal = 63.5 * sin(2 * acos(-1) * 150 * (16 * i + 15 - 128) / Length);
        error = fmax(error, fabs(tone.bytes[2*i] - ideal));
    }
    assert(error < 1);
    for (unsigned i = 0; i < Length; i++) data[i] = sin(2 * acos(-1) * 3200 * i / Length);
    Output high = convert(data, 31);
    for (unsigned i = 128; i < high.used; i++) assert(!high.bytes[i]);
    for (unsigned i = 0; i < Length; i++) data[i] = i < Length / 2 ? 4 : -4;
    Output loud = convert(data, 1024);
    assert(loud.bytes[400] > 120 && loud.bytes[4000] < -120);
    printf("PASS 48 kHz to 3 kHz, dual mono, 64-frame blocks, split input, silence, polarity, limiting, "
           "3.2 kHz rejection and 150 Hz peak error %.3f/127\n", error);
}
