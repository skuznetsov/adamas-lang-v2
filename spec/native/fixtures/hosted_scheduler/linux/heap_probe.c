/*
 * Link with Linux heap_observe.c and the generated scalar_export.o using --wrap.
 * The first export call and every subsequent call are measured separately.
 * The delayed writer is a child process, so its allocations cannot affect
 * the counters in this process.
 */
#define _GNU_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);
extern uint64_t heap_observed_host_calls(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "heap_probe:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

/* Exercise every wrapped allocator and a hostile host-call substitute
 * before measurement. Volatile function pointers prevent call elision. */
static void check_observer(void)
{
    void *(*volatile allocate)(size_t) = malloc;
    void *(*volatile zeroed)(size_t, size_t) = calloc;
    void *(*volatile resize)(void *, size_t) = realloc;
    void (*volatile release)(void *) = free;
    void *(*volatile aligned)(size_t, size_t) = aligned_alloc;
    int (*volatile memalign_fn)(void **, size_t, size_t) = posix_memalign;
    uint64_t a = heap_observed_allocations(), f = heap_observed_releases();
    void *p = allocate(43);
    CHECK(p != NULL);
    ((volatile unsigned char *)p)[0] = 42;
    p = resize(p, 87);
    CHECK(p != NULL);
    release(p);
    p = zeroed(2, 16);
    CHECK(p != NULL);
    release(p);
    p = aligned(16, 32);
    CHECK(p != NULL);
    release(p);
    p = NULL;
    CHECK(memalign_fn(&p, 16, 32) == 0 && p != NULL);
    release(p);
    CHECK(heap_observed_allocations() == a + 5 && heap_observed_releases() == f + 4);
    a = heap_observed_allocations();
    f = heap_observed_releases();
    uint64_t calls = heap_observed_host_calls();
    struct timespec now;
    int (*volatile clock_fn)(clockid_t, struct timespec *) = clock_gettime;
    CHECK(clock_fn(CLOCK_MONOTONIC, &now) == 0);
    CHECK(heap_observed_host_calls() == calls + 1);
    CHECK(heap_observed_allocations() == a + 1 && heap_observed_releases() == f + 1);

    /* Each syscall wrapper must be active in this executable. */
    calls = heap_observed_host_calls();
    int pfd[2];
    CHECK(pipe(pfd) == 0);
    int flags = fcntl(pfd[0], F_GETFL);
    CHECK(flags >= 0 && fcntl(pfd[0], F_SETFL, flags | O_NONBLOCK) == 0);
    CHECK(write(pfd[1], "x", 1) == 1);
    char byte;
    CHECK(read(pfd[0], &byte, 1) == 1 && byte == 'x');
    CHECK(poll(NULL, 0, 0) == 0);
    struct timespec zero = {0, 0};
    CHECK(ppoll(NULL, 0, &zero, NULL) == 0);
    CHECK(close(pfd[0]) == 0 && close(pfd[1]) == 0);
    CHECK(heap_observed_host_calls() == calls + 8);
}

/* Wait until the reader consumes the first byte, then leave it parked. */
static void delayed_writer(int read_fd, int write_fd, int complete)
{
    struct timespec tick = {0, 1000000}, delay = {0, 5000000};
    int available = 1;
    for (int i = 0; i < 2000 && available; ++i) {
        if (ioctl(read_fd, FIONREAD, &available) < 0)
            _exit(2);
        if (available)
            (void)nanosleep(&tick, NULL);
    }
    if (available)
        _exit(3);
    (void)nanosleep(&delay, NULL);
    if (complete && write(write_fd, "\x34", 1) != 1)
        _exit(4);
    _exit(0);
}

enum input_kind { COMPLETE, EMPTY, SHORT, INVALID };

static void run_case(enum input_kind kind, int mode)
{
    int pipe_fd[2] = {-1, -1};
    int output_fd[2];
    pid_t writer = -1;
    int32_t slot = -1;
    CHECK(pipe(output_fd) == 0);
    int output_flags = fcntl(output_fd[1], F_GETFL);
    CHECK(output_flags >= 0 && fcntl(output_fd[1], F_SETFL, output_flags | O_NONBLOCK) == 0);
    int32_t output = output_fd[1];
    if (kind != INVALID) {
        CHECK(pipe(pipe_fd) == 0);
        int flags = fcntl(pipe_fd[0], F_GETFL);
        CHECK(flags >= 0 && fcntl(pipe_fd[0], F_SETFL, flags | O_NONBLOCK) == 0);
        if (kind == COMPLETE || kind == SHORT) {
            CHECK(write(pipe_fd[1], "\x12", 1) == 1);
            writer = fork();
            CHECK(writer >= 0);
            if (writer == 0)
                delayed_writer(pipe_fd[0], pipe_fd[1], kind == COMPLETE);
        }
        CHECK(close(pipe_fd[1]) == 0);
        slot = pipe_fd[0];
    }

    struct heap_probe_result out = {-99, -99, -99};
    uint64_t calls = heap_observed_host_calls();
    uint64_t a = heap_observed_allocations(), f = heap_observed_releases();
    int status = heap_probe(&slot, &output, mode, &out);
    uint64_t after_a = heap_observed_allocations(), after_f = heap_observed_releases();
    CHECK(heap_observed_host_calls() == calls);

    if (writer > 0) {
        int result;
        pid_t waited;
        do { waited = waitpid(writer, &result, 0); } while (waited < 0 && errno == EINTR);
        CHECK(waited == writer && WIFEXITED(result) && WEXITSTATUS(result) == 0);
    }
    if (after_a != a || after_f != f) {
        fprintf(stderr, "heap_probe: kind=%d mode=%d allocations=%llu releases=%llu\n",
                kind, mode, (unsigned long long)(after_a - a), (unsigned long long)(after_f - f));
        _exit(1);
    }
    if (kind == INVALID) {
        CHECK(status == HEAP_PROBE_INVALID && slot == -1 && output == output_fd[1]);
        CHECK(out.value == 0 && out.cleanup == 0 && fcntl(output, F_GETFD) >= 0);
        CHECK(close(output) == 0);
        unsigned char byte;
        CHECK(read(output_fd[0], &byte, 1) == 0 && close(output_fd[0]) == 0);
        return;
    }
    CHECK(slot == -1 && output == -1);
    errno = 0;
    CHECK(fcntl(pipe_fd[0], F_GETFD) == -1 && errno == EBADF);
    errno = 0;
    CHECK(fcntl(output_fd[1], F_GETFD) == -1 && errno == EBADF);
    unsigned char marker[2] = {0};
    CHECK(read(output_fd[0], marker, sizeof(marker)) == 2);
    CHECK(marker[0] == 0x01 && marker[1] == 0x02);
    CHECK(read(output_fd[0], marker, 1) == 0 && close(output_fd[0]) == 0);
    CHECK(out.cleanup == 0);
    if (kind == COMPLETE)
        CHECK(status == HEAP_PROBE_OK && out.value == 0x1234 && out.detail == 0);
    else if (kind == EMPTY)
        CHECK(status == HEAP_PROBE_OK && out.value == -1 && out.detail == 0);
    else
        CHECK(status == HEAP_PROBE_SHORT && out.value == 0 && out.detail == 1);
}

int main(void)
{
    alarm(30);
    check_observer();
    for (int round = 0; round < 3; ++round) {
        for (int mode = 0; mode < 2; ++mode) {
            run_case(COMPLETE, mode);
            run_case(EMPTY, mode);
            run_case(SHORT, mode);
            run_case(INVALID, mode);
        }
    }
    check_observer();
    return 0;
}
