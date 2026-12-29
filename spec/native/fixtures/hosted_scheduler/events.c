/* Exercise the unsupported-filter fallback with a scripted clock and poll. */
#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <sys/event.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "events:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static int mode, blocked, spare, writer;
static uint64_t now;
static int rejected;

int kevent64(int queue, const struct kevent64_s *changes, int n, struct kevent64_s *events,
           int capacity, unsigned flags, const struct timespec *timeout) {
    CHECK(queue >= 0 && changes && n == 1 && !events && !capacity && !flags && !timeout);
    CHECK(!rejected++);
    errno = ENOTSUP;
    return -1;
}

uint64_t clock_gettime_nsec_np(clockid_t clock_id) {
    CHECK(clock_id == CLOCK_MONOTONIC);
    if (mode == 3) {
        errno = EINVAL;
        return 0;
    }
    return now;
}

int poll(struct pollfd *fds, nfds_t count, int timeout) {
    if (timeout == 0) return 0;
    CHECK(count == 2 && timeout == (blocked ? 5 : 9));
    CHECK(fds[0].fd != fds[1].fd && (fds[0].events & POLLIN) && (fds[1].events & POLLIN));
    if (!blocked++) {
        now += 4000001;
        errno = EINTR;
        return -1;
    }
    CHECK(blocked == 2);
    if (mode == 1) {
        for (int i = 0; i < 2; ++i) {
            CHECK(dup2(spare, fds[i].fd) == fds[i].fd);
            fds[i].revents = POLLNVAL;
        }
        return 2;
    }
    if (mode == 2) {
        errno = EIO;
        return -1;
    }
    /* A value becomes readable exactly at the receive deadline in mode 0.
     * Expire the wait before the reader is allowed to send. */
    now += mode == 0 ? 4999999 : 1000000;
    CHECK(write(writer, "x", 1) == 1);
    fds[0].revents = POLLIN | POLLHUP;
    return 1;
}

int main(void) {
    alarm(10);
    spare = open("/dev/null", O_RDONLY);
    CHECK(spare >= 0);
    const int statuses[] = {EVENTS_OK, EVENTS_LOST, EVENTS_IO, EVENTS_CLOCK, EVENTS_OK, EVENTS_OVERFLOW};
    const int details[] = {0, EBADF, EIO, EINVAL, 0, 0};
    for (int run = 0; run < 7; ++run) {
        mode = run % 6;
        int a[2], b[2];
        CHECK(pipe(a) == 0 && pipe(b) == 0);
        CHECK(fcntl(a[0], F_SETFL, O_NONBLOCK) == 0 && fcntl(b[0], F_SETFL, O_NONBLOCK) == 0);
        int32_t left = a[0], right = b[0];
        struct events_result out = {0};
        now = 1000000000;
        blocked = rejected = 0;
        writer = a[1];
        CHECK(events(&left, &right, mode, &out) == statuses[mode]);
        CHECK(blocked == (mode == 3 || mode == 5 ? 0 : 2));
        CHECK(!blocked || rejected == 1);
        CHECK(left == -1 && right == -1 && !out.cleanup && out.detail == details[mode]);
        CHECK(out.value == (mode == 0 ? 42 : mode == 4 ? 'x' : 0));
        if (mode == 1) {
            CHECK(close(a[0]) == 0 && close(b[0]) == 0);
        } else {
            CHECK(fcntl(a[0], F_GETFD) == -1 && errno == EBADF);
            CHECK(fcntl(b[0], F_GETFD) == -1 && errno == EBADF);
        }
        CHECK(close(a[1]) == 0 && close(b[1]) == 0);
    }
    CHECK(close(spare) == 0);
    return 0;
}
