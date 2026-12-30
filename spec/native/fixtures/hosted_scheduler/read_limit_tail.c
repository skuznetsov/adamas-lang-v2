#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "read_limit_tail:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static const unsigned char bytes[] = {11, 22, 33, 44, 3, 0xaa};

static void check_native(void)
{
    int pipe_fd[2], monitor, remaining = -1;
    int32_t slot;
    struct bounded_tail_result out = {0};
    CHECK(pipe(pipe_fd) == 0 && fcntl(pipe_fd[0], F_SETFL, O_NONBLOCK) == 0);
    monitor = dup(pipe_fd[0]);
    CHECK(monitor >= 0 && write(pipe_fd[1], bytes, sizeof(bytes)) == (ssize_t)sizeof(bytes) && close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = bounded_tail(&slot, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == BOUNDED_TAIL_INVALID);
    CHECK(slot == -1);
    CHECK(out.value == 0 && out.detail == 1 && out.cleanup == 0);
    CHECK(ioctl(monitor, FIONREAD, &remaining) == 0 && remaining == 0);
    CHECK(close(monitor) == 0);
}

static void check_replay(void)
{
    struct bounded_tail_replay_plan plan = {0};
    struct bounded_tail_replay_result out = {0};
    plan.count = sizeof(bytes);
    for (unsigned i = 0; i < sizeof(bytes); ++i)
        plan.events[i] = (struct bounded_tail_replay_event){i == 5 ? 2 : 0, 0, BOUNDED_TAIL_REPLAY_READ, bytes[i]};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = bounded_tail_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == BOUNDED_TAIL_REPLAY_INVALID && out.value == 0);
    CHECK(out.detail == 1 && out.cleanup == 0);
    CHECK(plan.elapsed_ms == 2 && plan.consumed == UINT64_C(0x3f) && plan.closed == UINT64_C(1));
}

int main(void)
{
    check_native();
    check_replay();
    return 0;
}
