#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "timeline:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static int closed(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

static void ready_pipes(int left[2], int right[2], int *left_monitor, int *right_monitor)
{
    CHECK(pipe(left) == 0 && pipe(right) == 0);
    CHECK(nonblock(left[0]) && nonblock(right[0]));
    CHECK(write(left[1], "L", 1) == 1 && write(right[1], "R", 1) == 1);
    *left_monitor = dup(left[0]);
    *right_monitor = dup(right[0]);
    CHECK(*left_monitor >= 0 && *right_monitor >= 0);
}

static void check_native(int mode, int expected_value, int left_remaining, int right_remaining)
{
    int left_pipe[2], right_pipe[2], left_monitor, right_monitor;
    ready_pipes(left_pipe, right_pipe, &left_monitor, &right_monitor);
    int32_t left = left_pipe[0], right = right_pipe[0];
    struct timeline_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = timeline(&left, &right, mode, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);

    CHECK(status == TIMELINE_OK && out.value == expected_value && !out.detail && !out.cleanup);
    CHECK(left == -1 && right == -1 && closed(left_pipe[0]) && closed(right_pipe[0]));
    int left_bytes = -1, right_bytes = -1;
    CHECK(ioctl(left_monitor, FIONREAD, &left_bytes) == 0);
    CHECK(ioctl(right_monitor, FIONREAD, &right_bytes) == 0);
    CHECK(left_bytes == left_remaining && right_bytes == right_remaining);
    CHECK(close(left_monitor) == 0 && close(right_monitor) == 0);
    CHECK(close(left_pipe[1]) == 0 && close(right_pipe[1]) == 0);
}

static int same_trace(const struct timeline_replay_plan *a,
                      const struct timeline_replay_plan *b)
{
    if (a->steps != b->steps) return 0;
    for (int32_t i = 0; i < a->steps; ++i) {
        if (a->trace[i].at_ms != b->trace[i].at_ms ||
            a->trace[i].task != b->trace[i].task ||
            a->trace[i].pc != b->trace[i].pc) return 0;
    }
    return 1;
}

static void set_read(struct timeline_replay_plan *plan, int index,
                     int at_ms, int slot, int byte)
{
    plan->events[index].at_ms = at_ms;
    plan->events[index].slot = slot;
    plan->events[index].op = TIMELINE_REPLAY_READ;
    plan->events[index].byte = byte;
}

static void check_replay(int mode, const struct timeline_replay_plan *plan,
                         int expected_value, uint64_t expected_elapsed,
                         uint64_t expected_consumed, uint64_t expected_closed,
                         struct timeline_replay_result *result,
                         struct timeline_replay_plan *trace_plan)
{
    struct timeline_replay_plan first_plan = *plan;
    struct timeline_replay_plan repeat_plan = *plan;
    struct timeline_replay_result again = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = timeline_replay(mode, &first_plan, result);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    int repeat_status = timeline_replay(mode, &repeat_plan, &again);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);

    CHECK(status == TIMELINE_REPLAY_OK && repeat_status == TIMELINE_REPLAY_OK);
    CHECK(result->value == expected_value && again.value == expected_value);
    CHECK(!result->detail && !again.detail && !result->cleanup && !again.cleanup);
    CHECK(first_plan.elapsed_ms == expected_elapsed && repeat_plan.elapsed_ms == expected_elapsed);
    CHECK(first_plan.consumed == expected_consumed && repeat_plan.consumed == expected_consumed);
    CHECK(first_plan.closed == expected_closed && repeat_plan.closed == expected_closed);
    CHECK(first_plan.steps > 0 && first_plan.steps <= TIMELINE_REPLAY_MAX_STEPS);
    CHECK(same_trace(&first_plan, &repeat_plan));
    *trace_plan = first_plan;
}

int main(void)
{
    alarm(10);

    /* Both real pipe bytes exist before entry; the right worker wins while
     * the left and timer workers are still asleep. */
    check_native(0, 'R' + 100, 1, 0);

    struct timeline_replay_plan simultaneous = {0};
    simultaneous.count = 2;
    set_read(&simultaneous, 0, 0, 0, 'L');
    set_read(&simultaneous, 1, 0, 1, 'R');
    struct timeline_replay_result native_order = {0};
    struct timeline_replay_plan native_trace = {0};
    check_replay(0, &simultaneous, 'R' + 100, 0, UINT64_C(2), UINT64_C(3),
                 &native_order, &native_trace);

    /* Delay only slot 1: the left timer wakes first and changes the winner. */
    struct timeline_replay_plan left_first = {0};
    left_first.count = 2;
    set_read(&left_first, 0, 0, 0, 'L');
    set_read(&left_first, 1, 2000, 1, 'R');
    struct timeline_replay_result reordered = {0};
    struct timeline_replay_plan reordered_trace = {0};
    check_replay(0, &left_first, 'L', 1000, UINT64_C(1), UINT64_C(3),
                 &reordered, &reordered_trace);
    CHECK(reordered.value != native_order.value && !same_trace(&reordered_trace, &native_trace));

    /* Hold both reads until after the timer channel has fired. */
    struct timeline_replay_plan timer_first = {0};
    timer_first.count = 2;
    set_read(&timer_first, 0, 4000, 0, 'L');
    set_read(&timer_first, 1, 4000, 1, 'R');
    struct timeline_replay_result timer_order = {0};
    struct timeline_replay_plan timer_trace = {0};
    check_replay(0, &timer_first, 277, 3000, UINT64_C(0), UINT64_C(3),
                 &timer_order, &timer_trace);
    CHECK(timer_order.value != reordered.value && !same_trace(&timer_trace, &reordered_trace));

    struct timeline_replay_plan timeout = {0};
    struct timeline_replay_result timed_out = {0};
    struct timeline_replay_plan timeout_trace = {0};
    check_replay(1, &timeout, -190, 1000, UINT64_C(0), UINT64_C(3),
                 &timed_out, &timeout_trace);

    return 0;
}
