#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) return __LINE__; \
} while (0)

static int check_native(int32_t mode, int32_t expected)
{
    struct parallel_await_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = parallel_await(mode, &out);
    CHECK(status == PARALLEL_AWAIT_OK && out.value == expected && !out.detail && !out.cleanup);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    return 0;
}

static int check_replay(int32_t mode, int32_t expected)
{
    struct parallel_await_replay_plan plan = {0};
    struct parallel_await_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = parallel_await_replay(mode, &plan, &out);
    CHECK(status == PARALLEL_AWAIT_REPLAY_OK && out.value == expected && !out.detail && !out.cleanup);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(!plan.elapsed_ms && !plan.count && !plan.consumed && !plan.closed);
    /* Replay retains both private tasks. The controller cancels after
       middle enters its scope and before leaf reaches its entry jump. */
    CHECK(plan.steps == (mode ? 205 : 261));
    int middle = 0, leaf = 0;
    for (int i = 0; i < plan.steps; ++i) {
        CHECK(!plan.trace[i].at_ms);
        middle += plan.trace[i].task == 3;
        leaf += plan.trace[i].task == 4;
    }
    CHECK(middle == (mode ? 8 : 24) && leaf == (mode ? 0 : 16));
    return 0;
}

int main(void)
{
    /* Four fresh scopes encode normal event order as 86892 and cancellation as 40004. */
    for (int i = 0; i < 12; ++i) {
        int32_t mode = i & 1;
        int32_t expected = mode ? 40004 : 86892;
        CHECK(!check_native(mode, expected));
        CHECK(!check_replay(mode, expected));
    }
    return 0;
}
