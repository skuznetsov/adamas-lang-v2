#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "read_limit:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static const unsigned char series_bytes[] = {1, 2, 255, 4, 5};
static const unsigned char invalid_bytes[] = {255, 1, 2, 3, 4};

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static void delayed_series_writer(int read_fd, int monitor_fd, int write_fd)
{
    struct timespec delay = {0, 5000000};
    (void)close(read_fd);
    (void)close(monitor_fd);
    (void)nanosleep(&delay, NULL);
    if (write(write_fd, series_bytes, sizeof(series_bytes)) != (ssize_t)sizeof(series_bytes))
        _exit(2);
    (void)close(write_fd);
    _exit(0);
}

static void check_native_series(void)
{
    int pipe_fd[2], monitor, remaining = -1, child_status;
    pid_t writer;
    int32_t slot;
    struct bounded_series_result out = {0};

    CHECK(pipe(pipe_fd) == 0 && nonblock(pipe_fd[0]));
    monitor = dup(pipe_fd[0]);
    CHECK(monitor >= 0);
    writer = fork();
    CHECK(writer >= 0);
    if (writer == 0)
        delayed_series_writer(pipe_fd[0], monitor, pipe_fd[1]);
    CHECK(close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = bounded_series(&slot, 2, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == BOUNDED_SERIES_OK && slot == -1);
    CHECK(out.value == 267053 && out.detail == 0 && out.cleanup == 0);
    CHECK(waitpid(writer, &child_status, 0) == writer && WIFEXITED(child_status) && WEXITSTATUS(child_status) == 0);
    CHECK(ioctl(monitor, FIONREAD, &remaining) == 0 && remaining == 0);
    CHECK(close(monitor) == 0);
}

static void check_native_invalid(int limit)
{
    int pipe_fd[2], monitor, remaining = -1;
    unsigned char observed[sizeof(invalid_bytes)];
    int32_t slot;
    struct bounded_series_result out = {0};

    CHECK(pipe(pipe_fd) == 0 && nonblock(pipe_fd[0]));
    monitor = dup(pipe_fd[0]);
    CHECK(monitor >= 0 && write(pipe_fd[1], invalid_bytes, sizeof(invalid_bytes)) == (ssize_t)sizeof(invalid_bytes));
    CHECK(close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = bounded_series(&slot, limit, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == BOUNDED_SERIES_INVALID && slot == -1);
    CHECK(out.value == 0 && out.detail == limit && out.cleanup == 0);
    CHECK(ioctl(monitor, FIONREAD, &remaining) == 0 && remaining == (int)sizeof(invalid_bytes));
    CHECK(read(monitor, observed, sizeof(observed)) == (ssize_t)sizeof(observed));
    CHECK(memcmp(observed, invalid_bytes, sizeof(observed)) == 0);
    CHECK(close(monitor) == 0);
}

static void check_replay_series(void)
{
    struct bounded_series_replay_plan plan = {0};
    struct bounded_series_replay_result out = {0};
    plan.count = 6;
    for (int i = 0; i < 5; ++i)
        plan.events[i] = (struct bounded_series_replay_event){5, 0, BOUNDED_SERIES_REPLAY_READ, series_bytes[i]};
    plan.events[5] = (struct bounded_series_replay_event){5, 0, BOUNDED_SERIES_REPLAY_EOF, 0};

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = bounded_series_replay(2, &plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == BOUNDED_SERIES_REPLAY_OK && out.value == 267053);
    CHECK(out.detail == 0 && out.cleanup == 0);
    CHECK(plan.elapsed_ms == 5 && plan.consumed == UINT64_C(63) && plan.closed == UINT64_C(1));
}

static void check_replay_invalid(int limit)
{
    struct bounded_series_replay_plan plan = {0};
    struct bounded_series_replay_result out = {0};
    plan.count = 2;
    plan.events[0] = (struct bounded_series_replay_event){0, 0, BOUNDED_SERIES_REPLAY_READ, 255};
    plan.events[1] = (struct bounded_series_replay_event){0, 0, BOUNDED_SERIES_REPLAY_READ, 4};

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = bounded_series_replay(limit, &plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == BOUNDED_SERIES_REPLAY_INVALID && out.value == 0);
    CHECK(out.detail == limit && out.cleanup == 0);
    CHECK(plan.consumed == 0 && plan.closed == UINT64_C(1));
}

int main(void)
{
    alarm(10);
    check_native_series();
    check_native_invalid(0);
    check_native_invalid(-1);
    check_native_invalid(INT32_MIN);
    check_native_invalid(5);
    check_replay_series();
    check_replay_invalid(0);
    check_replay_invalid(-1);
    check_replay_invalid(INT32_MIN);
    check_replay_invalid(5);
    return 0;
}
