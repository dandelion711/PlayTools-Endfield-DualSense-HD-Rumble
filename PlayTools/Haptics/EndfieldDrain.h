// The Wwise Unity queue must be read in full after every successful count.
// Chunk at a multiple of the device's 512-frame quantum. A short read leaves
// the queue state unknown. Do not query this device again in that session.
#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { CaptureCapacity = 65536 };
typedef uint32_t (*ReadMotion)(void *, uint32_t);

static inline bool drainMotion(uint32_t total, ReadMotion readBatch, void *target, uint32_t *last) {
    *last = 0;
    if (total > 48000u * 180u) return false;
    while (total) {
        uint32_t n = total > CaptureCapacity ? CaptureCapacity : total;
        if (readBatch(target, n) != n) return false;
        *last = n;
        total -= n;
    }
    return true;
}
