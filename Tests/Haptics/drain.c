#include "../../PlayTools/Haptics/EndfieldDrain.h"
#include <assert.h>
#include <stdio.h>

typedef struct { unsigned total, calls, failAt; } Queue;
static uint32_t readChunk(void *context, uint32_t n) {
    Queue *q = context;
    assert(n && n <= CaptureCapacity);
    if (++q->calls == q->failAt) return n - 1;
    q->total += n;
    return n;
}
int main(void) {
    unsigned cases[] = {0, 512, 65536, 66048, 2 * 65536, 43 * 48000, 48 * 48000 + 512};
    for (unsigned i = 0; i < sizeof(cases)/sizeof(*cases); ++i) {
        uint32_t n = cases[i], last;
        Queue q = {0};
        assert(drainMotion(n, readChunk, &q, &last));
        assert(n == q.total && last == (n ? (n - 1) % CaptureCapacity + 1 : 0));
    }
    uint32_t last;
    Queue q = {.failAt=2};
    assert(!drainMotion(43 * 48000, readChunk, &q, &last) && q.calls == 2);
    assert(!drainMotion(UINT32_MAX, readChunk, &q, &last) && q.calls == 2);
    puts("PASS capture drain, 43 second stall, short read and invalid size");
}
