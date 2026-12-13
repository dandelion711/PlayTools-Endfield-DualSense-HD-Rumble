// One local client (the Endfield Motion sink), one nonexclusive macOS writer.
// The only message from PlayTools is a timestamped block of vibration samples.
// The reverse direction is a one-byte readiness heartbeat.
#pragma once
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    uint64_t created;
    int8_t samples[128];
} MotionBlock;

static inline uint64_t motionNow(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); }

static inline int motionAddress(struct sockaddr_un *address, const char *path) {
    *address = (struct sockaddr_un){ .sun_len = sizeof(*address), .sun_family = AF_UNIX };
    return strlcpy(address->sun_path, path, sizeof(address->sun_path)) < sizeof(address->sun_path);
}

static inline int motionOptions(int fd) {
    int one = 1;
    return fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0 &&
           setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)) == 0;
}

static inline int motionConnect(const char *path) {
    struct sockaddr_un address;
    if (!motionAddress(&address, path)) { errno = ENAMETOOLONG; return -1; }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (motionOptions(fd) && connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0) return fd;
    int reason = errno;
    close(fd);
    errno = reason;
    return -1;
}

static inline int motionSend(int fd, const int8_t *pcm) {
    MotionBlock block = {.created = motionNow()};
    memcpy(block.samples, pcm, sizeof(block.samples));
    return send(fd, &block, sizeof(block), 0) == sizeof(block);
}
