#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "awaiting:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

static int check_native(int mode, int32_t expected)
{
    struct awaiting_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = awaiting(mode, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == AWAITING_OK && out.value == expected && !out.detail && !out.cleanup);
    return 0;
}

static int check_replay(int mode, int32_t expected, uint64_t elapsed)
{
    struct awaiting_replay_plan plan = {0};
    struct awaiting_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = awaiting_replay(mode, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == AWAITING_REPLAY_OK && out.value == expected && !out.detail && !out.cleanup);
    CHECK(plan.elapsed_ms == elapsed);
    CHECK(plan.steps > 0 && plan.steps <= AWAITING_REPLAY_MAX_STEPS);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native(0, 94));
    CHECK(!check_native(1, 51));
    CHECK(!check_native(2, 94));
    CHECK(!check_replay(0, 94, 7));
    CHECK(!check_replay(1, 51, 3));
    CHECK(!check_replay(2, 94, 10));
    return 0;
}
