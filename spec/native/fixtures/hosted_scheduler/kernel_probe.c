/* Direct transitions bypass libc's sanitizer interceptors. Exercise the
 * actual private helpers at a page boundary, including a bad length. */
#define _DARWIN_C_SOURCE
#define AD_NO_ALLOC 1
#define AD_HAS_IO 1
#define AD_HAS_TIMER 1
#define AD_HAS_READ 1
#define AD_HAS_WRITE 1
#define AD_HAS_WATCHES 1
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/event.h>
#include <sys/time.h>
#include <unistd.h>
#include "kernel.h"

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "kernel:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static volatile sig_atomic_t interrupted;
static void mark(int sig) { (void)sig; interrupted = 1; }

static void clocks(void)
{
    uint32_t scale[2] = {0};
    mach_timebase_info_data_t oracle;
    CHECK(!ad_sys_timebase(scale) && scale[0] && scale[1]);
    CHECK(!mach_timebase_info(&oracle));
    CHECK(scale[0] == oracle.numer && scale[1] == oracle.denom);
    uint64_t start = mach_continuous_time();
    uint64_t ticks = ad_sys_ticks();
    CHECK(start <= ticks && ticks <= mach_continuous_time());

    /* The oracle alone may use compiler-rt for wide division. */
    uint64_t samples[] = {ticks, 1, UINT64_MAX / 125 + 1, UINT64_MAX / 2, UINT64_MAX};
    uint32_t ratios[][2] = {{125, 3}, {1, 1}, {3, 125}, {UINT32_MAX, UINT32_MAX - 1}};
    for (unsigned i = 0; i < sizeof(samples) / sizeof(*samples); ++i) {
        for (unsigned j = 0; j < sizeof(ratios) / sizeof(*ratios); ++j) {
            uint32_t n = ratios[j][0], d = ratios[j][1];
            __uint128_t expected = (__uint128_t)samples[i] * n / d;
            CHECK(ad_nanoseconds(samples[i], n, d) == (expected > UINT64_MAX ? 0 : (uint64_t)expected));
        }
    }
    CHECK(!ad_nanoseconds(32, 1, 0) && !ad_nanoseconds(32, 0, 1));
}

int main(void)
{
    alarm(10);
    clocks();
    size_t page = (size_t)getpagesize();
    char *mem = mmap(NULL, 2 * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(mem != MAP_FAILED && !mprotect(mem + page, page, PROT_NONE));
    char *edge = mem + page - 1;
    int p[2];
    CHECK(!pipe(p) && !fcntl(p[0], F_SETFL, O_NONBLOCK));
    CHECK(ad_sys_flags(p[0]) & O_NONBLOCK);
    errno = EDOM;
    CHECK(ad_sys_read(p[0], edge, 1) == -EAGAIN && errno == EDOM);
    CHECK(ad_sys_flags(-1) == -EBADF && ad_sys_close(-1) == -EBADF && errno == EDOM);
    *edge = 42;
    CHECK(ad_sys_write(p[1], edge, 1) == 1);
    *edge = 0;
    CHECK(ad_sys_read(p[0], edge, 1) == 1 && *edge == 42);
    CHECK(ad_sys_write(p[1], edge, 2) == -EFAULT);
    CHECK(write(p[1], "ab", 2) == 2);
    CHECK(ad_sys_read(p[0], edge, 2) == -EFAULT);
    CHECK(ad_sys_poll((struct pollfd *)(mem + page), 1, 0) == -EFAULT);
    int kq = ad_sys_kqueue();
    CHECK(kq >= 0);
    struct kevent64_s change;
    struct kevent64_s *events = (struct kevent64_s *)(mem + page - sizeof(change));
    uint64_t tag = UINT64_C(0xfedcba9800001234);
    EV_SET64(&change, p[0], EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, tag, 0, 0);
    CHECK(ad_sys_kevent64(kq, &change, 1, NULL, 0, 0, NULL) == 0);
    errno = EDOM;
    CHECK(ad_sys_kevent64(-1, NULL, 0, events, 1, KEVENT_FLAG_IMMEDIATE, NULL) == -EBADF && errno == EDOM);
    CHECK(ad_sys_kevent64(kq, NULL, 0, events, 1, KEVENT_FLAG_IMMEDIATE, NULL) == 1);
    CHECK(events[0].ident == (uintptr_t)p[0] && events[0].filter == EVFILT_READ &&
          events[0].udata == tag);
    /* EV_CLEAR leaves no new edge. Neither the immediate nor the finite
     * wait may turn into an indefinite wait by dropping x5 or x6. */
    CHECK(ad_sys_kevent64(kq, NULL, 0, events, 1, KEVENT_FLAG_IMMEDIATE, NULL) == 0);
    struct timespec timeout = {0, 1000000};
    CHECK(ad_sys_kevent64(kq, NULL, 0, events, 1, 0, &timeout) == 0);
    CHECK(ad_sys_kevent64(kq, NULL, 0, events, 1, 0,
                          (const struct timespec *)(mem + page)) == -EFAULT && errno == EDOM);
    CHECK(!ad_sys_close(kq));
    CHECK(!ad_sys_close(p[0]) && !ad_sys_close(p[1]));
    CHECK(!munmap(mem, 2 * page));

    struct sigaction action = {0};
    action.sa_handler = mark;
    CHECK(!sigemptyset(&action.sa_mask) && !sigaction(SIGALRM, &action, NULL));
    struct itimerval timer = {{0, 10000}, {0, 10000}};
    CHECK(!setitimer(ITIMER_REAL, &timer, NULL));
    CHECK(ad_sys_poll(NULL, 0, 1000) == -EINTR && interrupted);
    return 0;
}
