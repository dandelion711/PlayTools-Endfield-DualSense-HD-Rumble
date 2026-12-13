// Native macOS, nonexclusive Bluetooth output. Packet layout cross-checked
// against MacGameFix engine/patches/wine-11.0/0004-winebus-bluetooth.patch.
#include <IOKit/hid/IOHIDManager.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <stdint.h>

typedef struct {
    IOHIDManagerRef manager;
    IOHIDDeviceRef pad;
    unsigned sequence, index;
    uint64_t maxWrite;
} Sender;

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); }
static void waitUntil(uint64_t deadline) {
    uint64_t t = now();
    if (t < deadline) usleep((useconds_t)((deadline - t) / 1000));
}

static void releasePad(Sender *s) {
    if (s->pad) {
        IOHIDDeviceClose(s->pad, kIOHIDOptionsTypeNone);
        CFRelease(s->pad);
    }
    if (s->manager) CFRelease(s->manager);
    *s = (Sender){0};
}

static int number(IOHIDDeviceRef pad, CFStringRef key) {
    CFTypeRef value = IOHIDDeviceGetProperty(pad, key);
    int n = 0;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value,kCFNumberIntType,&n);
    return n;
}

static int connectPad(Sender *s) {
    s->manager = IOHIDManagerCreate(NULL, 0);
    if (!s->manager) return 0;
    int vendor = 0x054c, product = 0x0ce6;
    CFNumberRef vid = CFNumberCreate(NULL,kCFNumberIntType,&vendor);
    CFNumberRef pid = CFNumberCreate(NULL,kCFNumberIntType,&product);
    const void *keys[] = {CFSTR(kIOHIDVendorIDKey),CFSTR(kIOHIDProductIDKey),CFSTR(kIOHIDTransportKey)};
    const void *values[] = {vid,pid,CFSTR("Bluetooth")};
    CFDictionaryRef match = CFDictionaryCreate(NULL,keys,values,3,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    IOHIDManagerSetDeviceMatching(s->manager,match);
    CFRelease(match);
    CFRelease(vid);
    CFRelease(pid);
    CFSetRef devices = IOHIDManagerCopyDevices(s->manager);
    CFIndex count = devices ? CFSetGetCount(devices) : 0;
    if (count == 1) {
        IOHIDDeviceRef pad;
        CFSetGetValues(devices,(const void **)&pad);
        fprintf(stderr,"DualSense maxOutput=%d usage=%d\n",number(pad,CFSTR(kIOHIDMaxOutputReportSizeKey)),number(pad,CFSTR(kIOHIDPrimaryUsageKey)));
        if (IOHIDDeviceConformsTo(pad,1,5)) {
            IOReturn status = IOHIDDeviceOpen(pad,kIOHIDOptionsTypeNone);
            if (!status) s->pad = (IOHIDDeviceRef)CFRetain(pad);
            else fprintf(stderr,"Open error 0x%x\n",status);
        }
    } else fprintf(stderr,"Expected one Bluetooth DualSense, found %ld\n",count);
    if (devices) CFRelease(devices);
    if (!s->pad) releasePad(s);
    return s->pad != NULL;
}

static int sendPacket(Sender *s, uint8_t *packet, size_t size) {
    packet[1] = (uint8_t)(s->sequence++ << 4);
    // CRC32 of Bluetooth HID output prefix 0xa2 followed by the report.
    uint32_t crc = UINT32_MAX;
    for (size_t i = 0; i <= size - 4; ++i) {
        crc ^= i ? packet[i-1] : 0xa2;
        for (int bit = 0; bit < 8; ++bit) crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320u : 0);
    }
    crc = ~crc;
    memcpy(packet + size - 4,&crc,4);
    uint64_t begin = now();
    IOReturn status = IOHIDDeviceSetReport(s->pad,kIOHIDReportTypeOutput,packet[0],packet,size);
    uint64_t elapsed = now() - begin;
    if (elapsed > s->maxWrite) s->maxWrite = elapsed;
    if (status) fprintf(stderr,"HID 0x%x error 0x%x\n",packet[0],status);
    return status == kIOReturnSuccess;
}

static int mode(Sender *s, int pcm) {
    uint8_t control[78] = {0x31,0,0x10,pcm ? 0 : 3};
    s->index = 0;
    return sendPacket(s,control,sizeof control);
}

static int play(Sender *s, const int8_t *samples) {
    unsigned index = s->index++;
    uint8_t report[206] = {0x33,0,0x91,7,0xfe,48,48,48,48,48,0,0xd2,64};
    if (index) {
        uint8_t header[] = {0x32,0,0x91,3,0x62,48,(uint8_t)(2 * index),0xd2,64};
        memset(report,0,sizeof report);
        memcpy(report,header,sizeof header);
    }
    memcpy(report + (index ? 9 : 13),samples,128);
    return sendPacket(s,report,index ? 142 : 206);
}

static int test(Sender *s) {
    if (!mode(s,1)) return 0;
    uint64_t start = now() + 30000000;
    int ok = 1;
    for (unsigned block = 0; block < 144; ++block) {
        int8_t pcm[128] = {0};
        for (unsigned i = 0; i < 64; ++i) {
            double t = (block * 64 + i) / 3000.;
            unsigned effect = (unsigned)t;
            t -= effect;
            if (t >= 0.32 || effect >= 3) continue;
            double phase = effect == 0 ? 65*t : effect == 1 ? 170*t : (230-260*t)*t;
            double level = 90 * sin(2 * M_PI * phase) * fmin(1,t*120) * fmin(1,(.32-t)*50);
            if (effect != 1) pcm[i*2] = (int8_t)level;
            if (effect != 0) pcm[i*2+1] = (int8_t)level;
        }
        waitUntil(start + block * 64000000000ULL / 3000);
        if (!play(s,pcm)) { ok = 0; break; }
    }
    usleep(30000);
    return mode(s,0) && ok;
}

#include "../../PlayTools/Haptics/EndfieldStream.h"
#include <poll.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/file.h>

static volatile sig_atomic_t quitting;
static void terminate(int sig) { (void)sig; quitting = 1; }

enum { period = 21333333, maxAge = 65000000, capacity = 3,
       headroom = 6000000, minimumSpacing = 16000000 };
typedef struct {
    MotionBlock queue[capacity];
    unsigned head, count, drops, starved, reports, active, silence;
    uint64_t next, earliest, maxLate, maxAgeAtReceipt;
    unsigned droppedActive, overflow, inputActive, slowWrites;
    uint64_t onsetDelay, maxOnsetDelay;
    unsigned starts;

} Playback;

static int silent(const MotionBlock *block) {
    static const int8_t zero[128];
    return !memcmp(block->samples,zero,sizeof(zero));
}
static void discard(Playback *p) {
    p->head = (p->head+1) % capacity;
    --p->count;
}
static void enqueue(Playback *p, MotionBlock block, uint64_t t) {
    p->inputActive += !silent(&block);
    uint64_t age = t - block.created;
    if (age > p->maxAgeAtReceipt) p->maxAgeAtReceipt = age;
    if (age > maxAge) {
        ++p->drops;
        p->droppedActive += !silent(&block);
        return;
    }
    if (!p->next && silent(&block)) return;
    if (!p->next) {
        // Reserve a little room for uneven capture callbacks. Time already
        // spent in transit counts toward the budget, even on the first hit.
        p->next = age < headroom ? block.created + headroom : t;
        p->earliest = 0;
        p->silence = 0;
    }
    if (p->count == capacity) {
        p->droppedActive += !silent(&p->queue[p->head]);
        discard(p);
        ++p->drops;
        ++p->overflow;
    }
    p->queue[(p->head + p->count++) % capacity] = block;
}
// Wait for a missing continuation only. poll wakes as soon as the socket
// has data. Never replace a slightly late block with 21 ms of silence.
static uint64_t writeDeadline(const Playback *p) {
    if (!p->next) return 0;
    uint64_t due = p->next > p->earliest ? p->next : p->earliest;
    return p->count ? due : due + period / 2;
}

// A blocked HID call should not shift the whole effect. Keep the sample
// clock and catch up by at most 5.33 ms per report once the link recovers.
static void advanceClock(Playback *p, uint64_t sent) {
    p->next += period;
    if (p->next < sent) p->next = sent;
    p->earliest = sent + minimumSpacing;
}

static int tick(Sender *s, Playback *p, uint64_t t) {
    if (!p->next || t < writeDeadline(p)) return 1;
    if (t - p->next > p->maxLate) p->maxLate = t - p->next;
    while (p->count && t - p->queue[p->head].created > maxAge) {
        p->droppedActive += !silent(&p->queue[p->head]);
        discard(p);
        ++p->drops;
    }
    MotionBlock block = {0};
    if (p->count) { block = p->queue[p->head]; discard(p); }
    else ++p->starved;
    uint64_t begin = now();
    if (!s->index && !silent(&block)) {
        uint64_t delay = begin - block.created;
        p->onsetDelay += delay;
        if (delay > p->maxOnsetDelay) p->maxOnsetDelay = delay;
        ++p->starts;
    }
    if (!play(s,block.samples)) return 0;
    p->slowWrites += now() - begin > period;
    ++p->reports;
    if (silent(&block)) ++p->silence;
    else { p->silence = 0; ++p->active; }
    advanceClock(p, begin);
    // Keep queued attacks. Silence may be arriving faster than we play it,
    // so an empty queue alone is not a reliable end-of-effect indication.
    if (p->silence >= 4) {
        while (p->count && silent(&p->queue[p->head])) discard(p);
    }
    if (p->silence >= 4 && !p->count) {
        p->next = 0;
        // No new native player starts while PCM owns this route. Prime the
        // next burst here instead of making the next attack pay the setup delay.
        if (!mode(s,1)) return 0;
    }
    return 1;
}

typedef struct {
    MotionBlock input;
    size_t used;
    uint64_t received;
} Receiver;

// A synchronous HID write may occupy more than one block period. Consume
// the backlog before deciding to insert silence. One recv per tick can keep
// fresh data stuck behind an expired block for an entire effect.
static int receiveReady(int fd, Receiver *r, Playback *p) {
    for (unsigned i = 0; i < 32; ++i) {
        ssize_t n = recv(fd, (char *)&r->input + r->used, sizeof(r->input) - r->used, 0);
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 1;
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        r->used += (size_t)n;
        if (r->used == sizeof(r->input)) {
            r->received = now();
            enqueue(p, r->input, r->received);
            r->used = 0;
        }
    }
    return 1;
}

static void stream(int fd, Sender *s) {
    Receiver r = {.received = now()};
    Playback p = {0};
    uint64_t beat = 0, logAt = 0;
    fprintf(stderr,"PCM client connected\n");
    while (!quitting) {
        uint64_t t = now();
        if (t >= beat) {
            if (send(fd,"P",1,0) != 1) break;
            beat = t + 50000000;
        }
        if (t - r.received > 1500000000) break;
        if (t >= logAt && p.reports) {
            fprintf(stderr,"PCM reports=%u active=%u stale=%u empty=%u\n",p.reports,p.active,p.drops,p.starved);
            fprintf(stderr,"inputActive=%u lostActive=%u slowWrites=%u maxHID=%.1fms maxReceive=%.1fms\n",
                    p.inputActive,p.droppedActive,p.slowWrites,s->maxWrite/1e6,p.maxAgeAtReceipt/1e6);
            if (p.starts) {
                fprintf(stderr,"starts=%u meanFirstBlockMs=%.2f maxFirstBlockMs=%.2f\n",
                        p.starts,p.onsetDelay / 1e6 / p.starts,p.maxOnsetDelay / 1e6);
            }
            logAt = t + 2000000000;
        }
        uint64_t deadline = writeDeadline(&p);
        uint64_t due = deadline && deadline < beat ? deadline : beat;
        int timeout = due > t ? (int)((due - t + 999999)/1000000) : 0;
        struct pollfd client = {fd,POLLIN,0};
        if (poll(&client,1,timeout) < 0 && errno != EINTR) break;
        if (client.revents & (POLLHUP|POLLERR|POLLNVAL)) break;
        if (client.revents & POLLIN) {
            int idle = !p.next;
            if (!receiveReady(fd,&r,&p)) break;
            // Reacquire PCM at the beginning of each burst, after Core Haptics
            // has issued its zero-intensity pre-start command.
            if (idle && p.next && !p.reports && !mode(s,1)) break;
        }
        if (!tick(s,&p,now())) break;
    }
    if (s->index) {
        int8_t zero[128] = {0};
        play(s,zero);
        usleep(30000);
    }
    mode(s,0);
    if (p.starts) fprintf(stderr,"PCM onsets=%u meanFirstBlockMs=%.3f maxFirstBlockMs=%.3f\n",
                          p.starts,p.onsetDelay/1e6/p.starts,p.maxOnsetDelay/1e6);
    fprintf(stderr,"PCM droppedActive=%u overflow=%u maxReceiveMs=%.1f maxLateMs=%.1f maxHIDMs=%.1f\n",
            p.droppedActive,p.overflow,p.maxAgeAtReceipt / 1e6,p.maxLate / 1e6,s->maxWrite / 1e6);
    fprintf(stderr,"PCM client ended reports=%u active=%u stale=%u empty=%u\n",p.reports,p.active,p.drops,p.starved);
}

static int serveAt(const char *path, const char *marker) {
    struct sockaddr_un address;
    if (!motionAddress(&address,path)) return 1;
    umask(0077);
    char lockPath[128];
    snprintf(lockPath,sizeof(lockPath),"%s.lock",path);
    int lock = open(lockPath,O_CREAT|O_RDWR|O_NOFOLLOW,0600);
    if (lock < 0 || flock(lock,LOCK_EX|LOCK_NB) < 0) { perror("writer lock"); return 1; }
    struct stat attr;
    if (!lstat(path,&attr) && (!S_ISSOCK(attr.st_mode) || attr.st_uid != getuid() || unlink(path))) return 1;
    int server = socket(AF_UNIX,SOCK_STREAM,0);
    if (server < 0 || bind(server,(struct sockaddr *)&address,sizeof(address)) || listen(server,1)) {
        perror("writer socket"); return 1;
    }
    if (marker) {
        // The shared cache lock is held. Replace only our own stale symlink.
        if (!lstat(marker, &attr) && (!S_ISLNK(attr.st_mode) || attr.st_uid != getuid() || unlink(marker))) {
            close(server);
            unlink(path);
            return 1;
        }
        if (symlink(path, marker)) {
            close(server);
            unlink(path);
            return 1;
        }
    }
    signal(SIGINT,terminate);
    signal(SIGTERM,terminate);
    signal(SIGHUP,terminate);
    fprintf(stderr,"PCM listener ready\n");
    while (!quitting) {
        struct pollfd incoming = {server,POLLIN,0};
        if (poll(&incoming,1,250) < 1) continue;
        int fd = accept(server,NULL,NULL);
        if (fd < 0) continue;
        uid_t uid;
        gid_t gid;
        Sender s = {0};
        if (!getpeereid(fd,&uid,&gid) && uid == getuid() && motionOptions(fd) && connectPad(&s)) {
            stream(fd,&s);
            releasePad(&s);
        }
        close(fd);
    }
    close(server);
    if (marker) unlink(marker);
    unlink(path);
    close(lock);
    return 0;
}

static int serve(const char *path) {
    if (strlen(path) < sizeof(((struct sockaddr_un *)0)->sun_path)) return serveAt(path, NULL);
    // Keep the socket and lock inside the app container. Only the path passed
    // to bind/connect is shorter. No process-wide working-directory change.
    char parent[PATH_MAX], marker[PATH_MAX], temp[] = "/private/tmp/ef.XXXXXX";
    if (strlcpy(parent, path, sizeof parent) >= sizeof parent || path[0] != '/' ||
        snprintf(marker, sizeof marker, "%s.link", path) >= (int)sizeof marker) return 1;
    char *last = strrchr(parent, '/');
    if (!last || strcmp(last, "/ef-pcm")) return 1;
    *last = 0;
    if (!mkdtemp(temp)) return 1;
    char link[64], shortPath[80];
    snprintf(link, sizeof link, "%s/cache", temp);
    snprintf(shortPath, sizeof shortPath, "%s/ef-pcm", link);
    int result = 1;
    if (!symlink(parent, link)) {
        result = serveAt(shortPath, marker);
        unlink(link);
    }
    rmdir(temp);
    return result;
}

#ifndef MOTION_TEST
int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1],"--serve")) return serve(argv[2]);
    Sender s = {0};
    if (!connectPad(&s)) return 1;
    int ok = argc == 1 || (argc == 2 && !strcmp(argv[1],"--test") && test(&s));
    releasePad(&s);
    return !ok;
}
#endif
