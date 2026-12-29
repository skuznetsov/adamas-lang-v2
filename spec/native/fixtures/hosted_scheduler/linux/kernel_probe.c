/* Exercise the same private syscall helpers embedded by the compiler.
 * No libc syscall wrapper is used by the helpers. The libc clock and
 * descriptor operations below provide independent test oracles.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define AD_HAS_IO 1
#define AD_HAS_WATCHES 1
#define AD_HAS_READ 1
#define AD_HAS_WRITE 1
#define AD_HAS_TIMER 1
/* GCC ignores Clang's optnone attribute. The probe checks the ABI behavior
 * of the same source with either host C compiler. */
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wattributes"
#endif
#include "linux_kernel.h"
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic pop
#endif

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "linux kernel:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static volatile sig_atomic_t interrupted;
static void mark(int sig)
{
    (void)sig;
    interrupted = 1;
}

static int before_or_equal(struct timespec a, struct timespec b)
{
    return a.tv_sec < b.tv_sec || (a.tv_sec == b.tv_sec && a.tv_nsec <= b.tv_nsec);
}

static uint64_t ns(struct timespec t)
{
    return (uint64_t)t.tv_sec * UINT64_C(1000000000) + (uint64_t)t.tv_nsec;
}

static void clocks_and_waits(void)
{
    struct timespec first, sample, last;
    CHECK(clock_gettime(CLOCK_BOOTTIME, &first) == 0);
    errno = EDOM;
    CHECK(ad_sys_clock(&sample) == 0 && errno == EDOM);
    CHECK(clock_gettime(CLOCK_BOOTTIME, &last) == 0);
    CHECK(before_or_equal(first, sample) && before_or_equal(sample, last));
    errno = EDOM;
    CHECK(ad_sys_clock((struct timespec *)(uintptr_t)1) == -EFAULT && errno == EDOM);

    struct timespec invalid = {-1, 0};
    CHECK(ad_sys_poll(NULL, 0, &invalid) == -EINVAL && errno == EDOM);
    struct timespec zero = {0, 0};
    CHECK(ad_sys_poll((struct pollfd *)(uintptr_t)1, 1, &zero) == -EFAULT && errno == EDOM);

    struct sigaction action = {0};
    action.sa_handler = mark;
    CHECK(sigemptyset(&action.sa_mask) == 0 && sigaction(SIGALRM, &action, NULL) == 0);
    struct itimerval timer = {{0, 0}, {0, 10000}};
    struct timespec remaining = {0, 200000000};
    int rc = 0;
    /* If the process is descheduled between arming and entering ppoll,
     * the signal can arrive early. Retry that scheduling race. */
    for (unsigned attempt = 0; attempt < 5; ++attempt) {
        interrupted = 0;
        remaining = (struct timespec){0, 200000000};
        CHECK(setitimer(ITIMER_REAL, &timer, NULL) == 0);
        errno = EDOM;
        rc = ad_sys_poll(NULL, 0, &remaining);
        CHECK(errno == EDOM);
        if (rc == -EINTR)
            break;
        CHECK(rc == 0 && interrupted);
    }
    CHECK(rc == -EINTR && interrupted);
    CHECK(remaining.tv_sec == 0 && remaining.tv_nsec < 200000000);

    /* Linux ppoll modifies its timeout on interruption. The helper must
     * construct a new relative timeout for the next call. */
    CHECK(ad_sys_clock(&first) == 0);
    alarm(5);
    errno = EDOM;
    CHECK(ad_poll_wait(NULL, 0, 40) == 0 && errno == EDOM);
    alarm(0);
    CHECK(ad_sys_clock(&last) == 0 && before_or_equal(first, last));
    CHECK(ns(last) - ns(first) >= UINT64_C(40000000));
}

int main(void)
{
    alarm(10);
    clocks_and_waits();
    long page = sysconf(_SC_PAGESIZE);
    CHECK(page > 1);
    char *mem = mmap(NULL, (size_t)page * 2, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(mem != MAP_FAILED && mprotect(mem + page, (size_t)page, PROT_NONE) == 0);
    char *edge = mem + page - 1;
    int p[2];
    CHECK(pipe(p) == 0);
    int flags = fcntl(p[0], F_GETFL);
    CHECK(flags >= 0 && fcntl(p[0], F_SETFL, flags | O_NONBLOCK) == 0);
    errno = EDOM;
    CHECK((ad_sys_flags(p[0]) & O_NONBLOCK) && errno == EDOM);
    CHECK(ad_sys_flags(-1) == -EBADF && errno == EDOM);
    CHECK(ad_sys_close(-1) == -EBADF && errno == EDOM);
    CHECK(ad_sys_read(p[0], edge, 1) == -EAGAIN && errno == EDOM);
    CHECK(ad_sys_read(p[0], mem + page, 1) == -EAGAIN && errno == EDOM);
    *edge = 42;
    CHECK(ad_sys_write(p[1], edge, 1) == 1 && errno == EDOM);
    struct pollfd watch = {p[0], POLLIN, 0};
    CHECK(ad_poll_wait(&watch, 1, 0) == 1 && (watch.revents & POLLIN) && errno == EDOM);
    /* The last complete event ends exactly at PROT_NONE on both ABIs. */
    struct ad_ep_event *event = (struct ad_ep_event *)(mem + page - sizeof(*event));
    event->events = 1;
    event->data = UINT64_C(0x12345678abcdef01);
    int queue = ad_sys_epoll_create();
    CHECK(queue >= 0 && errno == EDOM);
    CHECK(ad_sys_epoll_ctl(queue, 1, p[0], event) == 0 && errno == EDOM);
    CHECK(ad_sys_epoll_ctl(queue, 1, p[0], event) == -EEXIST && errno == EDOM);
    CHECK(ad_sys_epoll_wait(queue, event, 0, 0) == -EINVAL && errno == EDOM);
    event->data = 0;
    CHECK(ad_sys_epoll_wait(queue, event, 1, 0) == 1 && errno == EDOM);
    CHECK((event->events & 1) && event->data == UINT64_C(0x12345678abcdef01));
    event->events = 1;
    event->data = 17;
    CHECK(ad_sys_epoll_ctl(queue, 3, p[0], event) == 0 && errno == EDOM);
    CHECK(ad_sys_epoll_wait(queue, event, 1, 0) == 1 && event->data == 17);
    CHECK(ad_sys_epoll_ctl(queue, 2, p[0], event) == 0 && errno == EDOM);
    CHECK(ad_sys_epoll_wait(queue, event, 1, 0) == 0 && errno == EDOM);
    CHECK(ad_sys_close(queue) == 0 && errno == EDOM);
    *edge = 0;
    CHECK(ad_sys_read(p[0], edge, 1) == 1 && *edge == 42 && errno == EDOM);
    CHECK(ad_sys_write(p[1], mem + page, 1) == -EFAULT && errno == EDOM);
    CHECK(ad_sys_write(p[1], edge, 1) == 1);
    CHECK(ad_sys_read(p[0], mem + page, 1) == -EFAULT && errno == EDOM);
    CHECK(ad_sys_close(p[0]) == 0 && ad_sys_close(p[1]) == 0 && errno == EDOM);
    CHECK(munmap(mem, (size_t)page * 2) == 0);
    return 0;
}
