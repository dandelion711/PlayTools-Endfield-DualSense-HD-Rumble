// No hardware needed. The clock, stale-frame and local disconnect tests run
// without opening the HID manager.
#define MOTION_TEST
#include "../../Tools/DualSense/sender.c"
#include <assert.h>

int main(void) {
    (void)serve;
    (void)test;
    Playback p = {0};
    uint64_t t = 1000000000;
    MotionBlock b = {.created = t};
    enqueue(&p,b,t);
    assert(!p.next && !p.count);
    b.samples[1] = -90;
    enqueue(&p,b,t + maxAge + 1);
    assert(!p.next && p.drops == 1);
    for (int i = 1; i <= 5; ++i) {
        b.samples[0] = i;
        enqueue(&p,b,t);
    }
    assert(p.count == 3 && p.drops == 3 && p.queue[p.head].samples[0] == 3);
    assert(p.droppedActive == 3 && p.overflow == 2);
    assert(p.next == t + headroom && writeDeadline(&p) == p.next);
    Playback continuing = {.next = t};
    assert(writeDeadline(&continuing) == t + period/2);
    // Already overdue by 5 ms when the block becomes available.
    enqueue(&continuing, b, t + 5000000);
    assert(writeDeadline(&continuing) == t);
    Playback warm = {.reports = 12};
    enqueue(&warm, b, t);
    assert(writeDeadline(&warm) == t + 6000000);
    // No extra prefill when a report already spent time in the socket.
    Playback delayed = {0};
    enqueue(&delayed, b, t + 9000000);
    assert(writeDeadline(&delayed) == t + 9000000);
    // 12 ms of capture jitter used to cause a synthetic silent report.
    uint64_t first = warm.next;
    advanceClock(&warm, first);
    discard(&warm);
    uint64_t late = t + period + 12000000;
    assert(writeDeadline(&warm) > late);
    b.created = late;
    enqueue(&warm, b, late);
    assert(writeDeadline(&warm) <= late);
    advanceClock(&warm, late);
    assert(writeDeadline(&warm) == late + minimumSpacing);
    advanceClock(&warm, writeDeadline(&warm));
    assert(writeDeadline(&warm) == first + 3 * period);
    // Two slow writes followed by a fast link. No back-to-back burst,
    // and no extra 21.33 ms delay carried over to the rest of the effect.
    Playback blocked = {.next = first, .count = 2};
    advanceClock(&blocked, first);
    advanceClock(&blocked, first + 30000000);
    advanceClock(&blocked, first + 60000000);
    for (int i = 0; i < 4; ++i) {
        uint64_t due = writeDeadline(&blocked);
        assert(due >= blocked.earliest);
        advanceClock(&blocked, due);
    }
    assert(writeDeadline(&blocked) == first + 7 * period);
    b.created = t;
    int pair[2];
    assert(!socketpair(AF_UNIX,SOCK_STREAM,0,pair));
    assert(motionOptions(pair[0]));
    assert(motionSend(pair[0],b.samples));
    MotionBlock received;
    assert(recv(pair[1],&received,sizeof(received),0) == sizeof(received));
    assert(!memcmp(received.samples,b.samples,128) && received.created <= now());
    // A delayed write left one old and two fresh blocks ready. Drain the
    // fresh ones in this turn, and assemble a split third block next turn.
    Receiver r = {0};
    Playback recovery = {0};
    MotionBlock old = {.samples = {80}};
    old.created = now() - 2 * maxAge;
    assert(send(pair[1],&old,sizeof(old),0) == sizeof(old));
    assert(motionSend(pair[1],b.samples) && motionSend(pair[1],b.samples));
    b.created = now();
    assert(send(pair[1],&b,9,0) == 9);
    assert(receiveReady(pair[0],&r,&recovery));
    assert(recovery.count == 2 && recovery.droppedActive == 1 && r.used == 9);
    assert(send(pair[1],(char *)&b+9,sizeof(b)-9,0) == sizeof(b)-9);
    assert(receiveReady(pair[0],&r,&recovery));
    assert(recovery.inputActive == 4 && recovery.count == 3 && !r.used);
    close(pair[1]);
    assert(!motionSend(pair[0],b.samples));
    close(pair[0]);
    puts("PASS writer bounded queue, stale frames, stereo data and closed socket");
}
