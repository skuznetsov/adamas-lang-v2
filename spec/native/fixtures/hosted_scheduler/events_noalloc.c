#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "events_noalloc:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

/* The timeout arm then waits for an actual byte. Interrupt the kernel
 * wait repeatedly and supply that byte well after the 9 ms deadline. */
static volatile sig_atomic_t writer, ticks;
static void tick(int sig)
{
    (void)sig;
    if (++ticks == 20 && write(writer, "x", 1) != 1) _exit(2);
    if (ticks == 500) _exit(3);
}

int main(void)
{
    struct sigaction action = {0};
    action.sa_handler = tick;
    CHECK(!sigemptyset(&action.sa_mask) && !sigaction(SIGALRM, &action, NULL));
    int modes[] = {0, 4, 5};
    for (unsigned i = 0; i < sizeof(modes) / sizeof(*modes); ++i) {
        int mode = modes[i];
        int a[2], b[2];
        CHECK(pipe(a) == 0 && pipe(b) == 0);
        CHECK(fcntl(a[0], F_SETFL, O_NONBLOCK) == 0 && fcntl(b[0], F_SETFL, O_NONBLOCK) == 0);
        if (mode == 4) CHECK(write(a[1], "x", 1) == 1);
        int32_t left = a[0], right = b[0];
        struct events_result out = {0};
        writer = a[1];
        ticks = mode == 0 ? 0 : 499;
        struct itimerval timer = {{0, 5000}, {0, 5000}};
        if (mode == 0) CHECK(!setitimer(ITIMER_REAL, &timer, NULL));
        else alarm(5);
        uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        int status = events(&left, &right, mode, &out);
        uint64_t elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start;
        alarm(0);
        CHECK(left == -1 && right == -1 && out.cleanup == 0);
        if (mode == 0) CHECK(status == EVENTS_OK && out.value == 42 && !out.detail && ticks >= 20 && elapsed >= 9000000);
        if (mode == 4) CHECK(status == EVENTS_OK && out.value == 'x' && !out.detail);
        if (mode == 5) CHECK(status == EVENTS_OVERFLOW && out.value == 0);
        CHECK(fcntl(a[0], F_GETFD) == -1 && errno == EBADF);
        CHECK(fcntl(b[0], F_GETFD) == -1 && errno == EBADF);
        CHECK(close(a[1]) == 0 && close(b[1]) == 0);
    }
    return 0;
}
