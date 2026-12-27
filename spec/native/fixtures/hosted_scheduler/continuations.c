#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)

static int check_mode(int mode, uint64_t elapsed)
{
    struct continuations_result native = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = continuations(mode, &native);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == CONTINUATIONS_OK && native.value == 133 && !native.detail && !native.cleanup);

    struct continuations_replay_plan plan = {0};
    struct continuations_replay_result replay = {0};
    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    status = continuations_replay(mode, &plan, &replay);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == CONTINUATIONS_REPLAY_OK && replay.value == native.value && !replay.detail && !replay.cleanup);
    CHECK(plan.elapsed_ms == elapsed && plan.steps > 0 && plan.steps <= CONTINUATIONS_REPLAY_MAX_STEPS);

    if (mode == 0) {
        /* Both services and the inner callback finish before the slow region. */
        int seen = 0;
        for (int i = 0; i < plan.steps; ++i) {
            if (plan.trace[i].at_ms == 7) seen |= 1;
            if (plan.trace[i].at_ms == 10) seen |= 2;
            if (plan.trace[i].at_ms == 12) seen |= 4;
        }
        CHECK(seen == 7);
    }
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_mode(0, 20));
    CHECK(!check_mode(1, 29));
    CHECK(!check_mode(2, 36));
    return 0;
}
