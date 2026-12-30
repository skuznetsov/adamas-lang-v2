#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)

static int check(int32_t mode, int32_t input, int status, int32_t value,
                 int32_t detail, uint64_t elapsed)
{
    struct results_result native = {0};
    struct results_replay_plan plan = {0};
    struct results_replay_result replay = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int actual = results(mode, input, &native);
    if (actual != status || native.value != value || native.detail != detail || native.cleanup) {
        fprintf(stderr, "mode %d native: status %d value %d detail %d cleanup %d\n",
                mode, actual, native.value, native.detail, native.cleanup);
        return __LINE__;
    }
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);

    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    actual = results_replay(mode, input, &plan, &replay);
    int expected_replay = status == RESULTS_OK ? RESULTS_REPLAY_OK : RESULTS_REPLAY_INVALID;
    if (actual != expected_replay || replay.value != value || replay.detail != detail ||
        replay.cleanup || plan.elapsed_ms != elapsed || !plan.steps ||
        plan.steps > RESULTS_REPLAY_MAX_STEPS) {
        fprintf(stderr, "mode %d replay: status %d value %d detail %d cleanup %d elapsed %llu steps %u\n",
                mode, actual, replay.value, replay.detail, replay.cleanup,
                (unsigned long long)plan.elapsed_ms, plan.steps);
        return __LINE__;
    }
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    return 0;
}

int main(void)
{
    alarm(15);
    CHECK(check(0, 0, RESULTS_OK, 53, 0, 3) == 0);
    CHECK(check(1, 0, RESULTS_OK, 404, 0, 2) == 0);
    CHECK(check(2, 0, RESULTS_OK, 2010, 0, 2) == 0);
    CHECK(check(3, 0, RESULTS_OK, 42, 0, 5) == 0);
    CHECK(check(4, 41, RESULTS_OK, 43, 0, 1) == 0);
    CHECK(check(4, -73, RESULTS_OK, 73, 0, 1) == 0);
    CHECK(check(5, 0, RESULTS_OK, 528, 0, 0) == 0);
    CHECK(check(6, 0, RESULTS_INVALID, 0, 2, 0) == 0);
    CHECK(check(7, 41, RESULTS_OK, 42, 0, 1) == 0);
    CHECK(check(7, -91, RESULTS_OK, -91, 0, 1) == 0);
    CHECK(check(8, 0, RESULTS_OK, -73, 0, 5) == 0);
    return 0;
}
