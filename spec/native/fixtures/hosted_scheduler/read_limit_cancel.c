#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "read_limit_cancel:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static void delayed_writer(int read_fd, int monitor_fd, int write_fd)
{
    struct timespec delay = {0, 50000000};
    (void)close(read_fd);
    (void)close(monitor_fd);
    (void)nanosleep(&delay, NULL);
    if (write(write_fd, "\xff", 1) != 1)
        _exit(2);
    (void)close(write_fd);
    _exit(0);
}

static void check_native(void)
{
    int pipe_fd[2], monitor, child_status, value = 0;
    pid_t writer;
    int32_t slot;
    struct read_limit_cancel_result out = {0};

    CHECK(pipe(pipe_fd) == 0 && fcntl(pipe_fd[0], F_SETFL, O_NONBLOCK) == 0);
    monitor = dup(pipe_fd[0]);
    CHECK(monitor >= 0);
    writer = fork();
    CHECK(writer >= 0);
    if (writer == 0)
        delayed_writer(pipe_fd[0], monitor, pipe_fd[1]);
    CHECK(close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = read_limit_cancel(&slot, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == READ_LIMIT_CANCEL_OK && slot == -1);
    CHECK(out.value == 99 && out.detail == 0 && out.cleanup == 0);
    CHECK(waitpid(writer, &child_status, 0) == writer && WIFEXITED(child_status) && WEXITSTATUS(child_status) == 0);
    CHECK(read(monitor, &value, 1) == 1 && value == 255);
    CHECK(close(monitor) == 0);
}

static void check_replay(void)
{
    struct read_limit_cancel_replay_plan plan = {0};
    struct read_limit_cancel_replay_result out = {0};
    plan.count = 1;
    plan.events[0] = (struct read_limit_cancel_replay_event){5, 0, READ_LIMIT_CANCEL_REPLAY_READ, 255};

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = read_limit_cancel_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == READ_LIMIT_CANCEL_REPLAY_OK && out.value == 99);
    CHECK(out.detail == 0 && out.cleanup == 0);
    CHECK(plan.elapsed_ms == 0 && plan.consumed == 0 && plan.closed == UINT64_C(1));
}

int main(void)
{
    check_native();
    check_replay();
    return 0;
}
