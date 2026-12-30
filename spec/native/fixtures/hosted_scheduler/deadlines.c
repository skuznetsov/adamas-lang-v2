#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "deadline mode %d line %d: %s\n", mode, __LINE__, #e); _exit(1); } } while (0)

static int mode, calls;
static uint64_t now;

uint64_t clock_gettime_nsec_np(clockid_t id) {
    CHECK(id == CLOCK_MONOTONIC && mode != 8);
    if (mode >= 5) { errno = EINVAL; return 0; }
    return now;
}

int poll(struct pollfd *fds, nfds_t count, int ms) {
    const int expected[] = {10, 10, 9, 2, INT32_MAX};
    CHECK(!fds && count == 0 && calls++ == 0 && mode < 5 && ms == expected[mode]);
    now = mode == 3 ? UINT64_MAX : now + (uint64_t)ms * 1000000;
    return 0;
}

int main(void) {
    alarm(10);
    for (mode = 0; mode <= 8; ++mode) {
        struct timing_result out = {0};
        now = mode == 3 ? UINT64_MAX - 1000001 : 1000000000;
        calls = 0;
        int failed = mode >= 5 && mode <= 7;
        CHECK(timing(mode, &out) == (failed ? TIMING_CLOCK : TIMING_OK));
        CHECK(out.value == (failed ? 0 : 42) && out.detail == (failed ? EINVAL : 0));
        CHECK(!out.cleanup && calls == (mode < 5));
    }
    return 0;
}
