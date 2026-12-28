#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "read_into:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static void delayed_writer(int read_fd, int monitor_fd, int write_fd)
{
    struct timespec tick = {0, 1000000};
    int available = 1;
    (void)close(read_fd);
    for (int i = 0; i < 2000 && available; ++i) {
        if (ioctl(monitor_fd, FIONREAD, &available) < 0)
            _exit(2);
        if (available)
            (void)nanosleep(&tick, NULL);
    }
    if (available)
        _exit(3);
    (void)close(monitor_fd);
    if (write(write_fd, "\xfe\x80", 2) != 2)
        _exit(4);
    (void)close(write_fd);
    _exit(0);
}

static void check_native(void)
{
    static const unsigned char first[] = {0x80, 0xff, 0x7f, 0x81, 0x42};
    int pipe_fd[2], monitor, remaining = -1, result;
    pid_t writer;
    int32_t slot;
    struct read_into_result out = {0};

    CHECK(pipe(pipe_fd) == 0 && nonblock(pipe_fd[0]));
    monitor = dup(pipe_fd[0]);
    CHECK(monitor >= 0 && write(pipe_fd[1], first, sizeof(first)) == (ssize_t)sizeof(first));
    writer = fork();
    CHECK(writer >= 0);
    if (writer == 0)
        delayed_writer(pipe_fd[0], monitor, pipe_fd[1]);
    CHECK(close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = read_into(&slot, 0, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == READ_INTO_OK && slot == -1);
    CHECK(out.value == 504375 && out.detail == 0 && out.cleanup == 0);
    CHECK(waitpid(writer, &result, 0) == writer && WIFEXITED(result) && WEXITSTATUS(result) == 0);
    errno = 0;
    CHECK(fcntl(pipe_fd[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(ioctl(monitor, FIONREAD, &remaining) == 0 && remaining == 0);
    CHECK(close(monitor) == 0);
}

static void check_closed_descriptor(void)
{
    int pipe_fd[2];
    int32_t slot;
    struct read_into_result out = {-99, -99, -99};

    CHECK(pipe(pipe_fd) == 0 && nonblock(pipe_fd[0]));
    slot = pipe_fd[0];
    CHECK(close(pipe_fd[0]) == 0);
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = read_into(&slot, 1, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == READ_INTO_INVALID && slot >= 0);
    CHECK(out.value == 0 && out.detail == EBADF && out.cleanup == 0);
    CHECK(close(pipe_fd[1]) == 0);
}

static void check_replay(void)
{
    struct read_into_replay_plan plan = {0};
    struct read_into_replay_result out = {0};
    static const int first[] = {0x80, 0xff, 0x7f, 0x81, 0x42};
    static const int second[] = {0xfe, 0x80};
    plan.count = 8;
    for (int i = 0; i < 5; ++i)
        plan.events[i] = (struct read_into_replay_event){0, 0, READ_INTO_REPLAY_READ, first[i]};
    for (int i = 0; i < 2; ++i)
        plan.events[5 + i] = (struct read_into_replay_event){5, 0, READ_INTO_REPLAY_READ, second[i]};
    plan.events[7] = (struct read_into_replay_event){9, 0, READ_INTO_REPLAY_EOF, 0};

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = read_into_replay(0, &plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == READ_INTO_REPLAY_OK && out.value == 504375);
    CHECK(out.detail == 0 && out.cleanup == 0);
    CHECK(plan.elapsed_ms == 9 && plan.consumed == UINT64_C(255) && plan.closed == UINT64_C(1));
    CHECK(plan.steps > 0 && plan.steps <= READ_INTO_REPLAY_MAX_STEPS);
}

int main(void)
{
    alarm(10);
    check_native();
    check_closed_descriptor();
    check_replay();
    return 0;
}
