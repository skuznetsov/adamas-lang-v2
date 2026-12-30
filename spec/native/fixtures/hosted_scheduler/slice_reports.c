#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "slice_reports:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static void check(const unsigned char *data, unsigned length, int observe, int expected)
{
    int fds[2];
    struct slice_reports_result out = {0};
    struct slice_reports_replay_result replay = {0};
    struct slice_reports_replay_plan plan = {0};
    CHECK(pipe(fds) == 0 && fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(write(fds[1], data, length) == (ssize_t)length && close(fds[1]) == 0);
    int32_t fd = fds[0];
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = slice_reports(&fd, observe, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    int ignored_failure = !observe && length > 8;
    CHECK(status == (ignored_failure ? SLICE_REPORTS_INVALID : SLICE_REPORTS_OK));
    CHECK(fd == -1 && out.detail == ignored_failure && !out.cleanup && out.value == expected);

    for (unsigned i = 0; i < length; ++i)
        plan.events[plan.count++] = (struct slice_reports_replay_event){0, 0, SLICE_REPORTS_REPLAY_READ, data[i]};
    plan.events[plan.count++] = (struct slice_reports_replay_event){0, 0, SLICE_REPORTS_REPLAY_EOF, 0};
    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    status = slice_reports_replay(observe, &plan, &replay);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == (ignored_failure ? SLICE_REPORTS_REPLAY_INVALID : SLICE_REPORTS_REPLAY_OK));
    CHECK(replay.value == expected && replay.detail == ignored_failure && !replay.cleanup);
    CHECK(plan.consumed == (UINT64_C(1) << (length + (length <= 8))) - 1);
    CHECK(plan.closed == 1 && !plan.elapsed_ms);
}

int main(void)
{
    const unsigned char records[] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 255};
    check(records, 0, 1, -1);
    check(records, 8, 1, 258 + 772 + 1286 + 1800);
    check(records, 10, 1, -2);
    check(records, 12, 1, -255);
    check(records, 8, 0, 0);
    check(records, 10, 0, 0);
    check(records, 12, 0, 0);
    return 0;
}
