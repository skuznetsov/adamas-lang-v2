#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "slice_move:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static const unsigned char older_bytes[] = {11, 13, 17, 19, 23};
static const unsigned char younger_bytes[] = {250, 3, 128, 5, 255};

static int make_input(const unsigned char *bytes, size_t count, int *read_fd)
{
    int pipe_fd[2];
    if (pipe(pipe_fd) || fcntl(pipe_fd[0], F_SETFL, O_NONBLOCK) < 0 ||
        write(pipe_fd[1], bytes, count) != (ssize_t)count || close(pipe_fd[1]))
        return 0;
    *read_fd = pipe_fd[0];
    return 1;
}

static void check_native(int mode, int expected)
{
    int older_fd, younger_fd;
    int32_t older_slot, younger_slot;
    struct slice_move_result out = {0};

    CHECK(make_input(older_bytes, sizeof(older_bytes), &older_fd));
    CHECK(make_input(younger_bytes, sizeof(younger_bytes), &younger_fd));
    older_slot = older_fd;
    younger_slot = younger_fd;

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = slice_move(&older_slot, &younger_slot, mode, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(older_slot == -1 && younger_slot == -1);
    if (mode == 4) {
        CHECK(status == SLICE_MOVE_INVALID && out.detail == 5 && out.cleanup == 0);
        return;
    }
    CHECK(status == SLICE_MOVE_OK);
    CHECK(out.value == expected && out.detail == 0 && out.cleanup == 0);
}

static void check_replay(int mode, int expected)
{
    struct slice_move_replay_plan plan = {0};
    struct slice_move_replay_result out = {0};
    plan.count = 10;
    for (int i = 0; i < 5; ++i) {
        plan.events[i] = (struct slice_move_replay_event){0, 0, SLICE_MOVE_REPLAY_READ, older_bytes[i]};
        plan.events[5 + i] = (struct slice_move_replay_event){0, 1, SLICE_MOVE_REPLAY_READ, younger_bytes[i]};
    }

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = slice_move_replay(mode, &plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    if (mode == 4) {
        CHECK(status == SLICE_MOVE_REPLAY_INVALID && out.detail == 5 && out.cleanup == 0);
        CHECK(plan.closed == UINT64_C(3));
        return;
    }
    CHECK(status == SLICE_MOVE_REPLAY_OK && out.value == expected);
    CHECK(out.detail == 0 && out.cleanup == 0);
    CHECK(plan.elapsed_ms == 0 && plan.consumed == UINT64_C(1023) && plan.closed == UINT64_C(3));
    /* The older child runs first. Once both have parked, cancellation
     * cannot requeue the stopped child or turn digest into a new task. */
    int first[] = {-1, -1, -1}, last[] = {-1, -1, -1};
    for (int i = 0; i < plan.steps; ++i) {
        int id = plan.trace[i].task;
        CHECK(id >= 0 && id < 3 && plan.trace[i].at_ms == 0);
        if (first[id] == -1) first[id] = i;
        last[id] = i;
    }
    CHECK(first[0] == 0 && first[1] > 0 && first[1] < first[2]);
    CHECK(last[0] > last[1] && last[0] > last[2]);
    if (mode == 1) CHECK(last[1] < first[2]);
    if (mode == 2 || mode == 3) CHECK(last[2] < last[1]);
    if (mode == 3) {
        /* Only the helper loops in task 2. Its final PC must already
         * have run earlier, alternating FIFO turns with the parent. */
        int prior = last[2] - 1;
        while (prior >= first[2] && (plan.trace[prior].task != 2 ||
               plan.trace[prior].pc != plan.trace[last[2]].pc)) --prior;
        CHECK(prior >= first[2]);
        for (int i = prior; i <= last[2]; ++i)
            CHECK(plan.trace[i].task == ((i - prior) % 2 ? 0 : 2));
    }
    if (mode == 0) CHECK(first[2] < last[1] && last[1] < last[2]);
}

int main(void)
{
    alarm(10);
    const int expected[] = {22012, 21996, 16, 16, 0};
    for (int mode = 0; mode < 5; ++mode) {
        check_native(mode, expected[mode]);
        check_replay(mode, expected[mode]);
    }
    return 0;
}
