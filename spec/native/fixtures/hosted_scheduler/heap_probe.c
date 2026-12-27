/*
 * Link with heap_observe.c built as a dylib and the generated scalar_export.o.
 * The first export call and every subsequent call are measured separately.
 * The delayed writer is a child process, so its allocations cannot affect
 * the counters in this process.
 */
#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <malloc/malloc.h>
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

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "heap_probe:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

/* A clock replacement that allocates and fails. Exercise it outside the
 * measurement to establish that this executable really owns the symbol. */
static volatile unsigned clock_calls;
uint64_t clock_gettime_nsec_np(clockid_t id)
{
    (void)id;
    ++clock_calls;
    char *(*volatile duplicate)(const char *) = strdup;
    char *copy = duplicate("unexpected libc clock call");
    CHECK(copy != NULL);
    free(copy);
    return 0;
}

static void check_observer(void)
{
    /*
     * Volatile function pointers prevent allocation elision. strdup exercises
     * a libc-internal allocation as well as the direct calls. The zone check
     * covers the Darwin allocation API independently.
     */
    void *(*volatile allocate)(size_t) = malloc;
    void (*volatile release)(void *) = free;
    char *(*volatile duplicate)(const char *) = strdup;
    uint64_t a = heap_observed_allocations(), f = heap_observed_releases();
    void *p = allocate(43);
    CHECK(p != NULL);
    ((volatile unsigned char *)p)[0] = 42;
    release(p);
    CHECK(heap_observed_allocations() > a && heap_observed_releases() > f);

    a = heap_observed_allocations();
    f = heap_observed_releases();
    char *copy = duplicate("libc allocation control");
    CHECK(copy != NULL && copy[0] == 'l');
    release(copy);
    CHECK(heap_observed_allocations() > a && heap_observed_releases() > f);

    a = heap_observed_allocations();
    f = heap_observed_releases();
    malloc_zone_t *zone = malloc_default_zone();
    p = malloc_zone_malloc(zone, 19);
    CHECK(p != NULL);
    malloc_zone_free(zone, p);
    CHECK(heap_observed_allocations() > a && heap_observed_releases() > f);

    a = heap_observed_allocations();
    f = heap_observed_releases();
    unsigned before = clock_calls;
    uint64_t (*volatile clock_ns)(clockid_t) = clock_gettime_nsec_np;
    CHECK(clock_ns(CLOCK_MONOTONIC_RAW) == 0 && clock_calls == before + 1);
    CHECK(heap_observed_allocations() > a && heap_observed_releases() > f);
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
    unsigned calls = clock_calls;
    uint64_t a = heap_observed_allocations(), f = heap_observed_releases();
    int status = heap_probe(&slot, &output, mode, &out);
    uint64_t after_a = heap_observed_allocations(), after_f = heap_observed_releases();
    CHECK(clock_calls == calls);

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
