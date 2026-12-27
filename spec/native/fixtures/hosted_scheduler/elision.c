#include "scalar_export.h"
#include "replay_export.h"
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "elision:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

static int check_native_case(int32_t value, int32_t count, int expected_status,
                             int32_t expected_value)
{
    struct elision_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = elision(value, count, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == expected_status);
    CHECK(out.value == expected_value && !out.detail && !out.cleanup);
    return 0;
}

static int check_native(void)
{
    CHECK(!check_native_case(5, 3, ELISION_OK, -9));
    CHECK(!check_native_case(-4, 4, ELISION_OK, -6));
    CHECK(!check_native_case(5, -2, ELISION_OK, 0));
    /* The first iteration overflows in its multiply. The following add and
       the remaining loop iteration must not run. */
    CHECK(!check_native_case(INT32_MAX, 2, ELISION_OVERFLOW, 0));
    for (int i = 0; i < 12; ++i)
        CHECK(!check_native_case(1, 96, ELISION_OK, -875232));
    return 0;
}

/* The ordinary dispatcher uses three initial steps, 24 per iteration,
   and two final steps. Check the exact task and PC for every visit. */
static int check_trace(const struct elision_replay_plan *plan, int count)
{
    static const int32_t initial[] = {0, 3, 4};
    static const int32_t iteration[][2] = {
        {0, 5}, {0, 6}, {0, 7}, {0, 8}, {1, 2}, {0, 9}, {1, 20}, {1, 21},
        {1, 22}, {2, 1}, {1, 23}, {2, 17}, {2, 18}, {2, 19}, {1, 24}, {1, 25},
        {1, 26}, {1, 27}, {0, 10}, {0, 11}, {0, 12}, {0, 13}, {0, 14}, {0, 15}
    };
    int width = (int)(sizeof(iteration) / sizeof(iteration[0]));
    CHECK(plan->steps == 5 + width * (count > 0 ? count : 0));
    for (int i = 0; i < plan->steps; ++i) {
        int task = 0, pc;
        if (i < 3) {
            pc = initial[i];
        } else if (i >= plan->steps - 2) {
            pc = i == plan->steps - 2 ? 5 : 16;
        } else {
            int step = (i - 3) % width;
            task = iteration[step][0];
            pc = iteration[step][1];
        }
        CHECK(!plan->trace[i].at_ms && plan->trace[i].task == task && plan->trace[i].pc == pc);
    }
    return 0;
}

static int check_replay_case(int32_t value, int32_t count, int expected_status,
                             int32_t expected_value)
{
    struct elision_replay_plan plan = {0};
    struct elision_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = elision_replay(value, count, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == expected_status && out.value == expected_value && !out.cleanup && !plan.elapsed_ms);
    if (status == ELISION_REPLAY_LIMIT) {
        CHECK(out.detail == ELISION_REPLAY_MAX_STEPS && plan.steps == ELISION_REPLAY_MAX_STEPS);
    } else if (status == ELISION_REPLAY_OVERFLOW) {
        CHECK(!out.detail && plan.steps == 18 && plan.trace[17].task == 1 && plan.trace[17].pc == 24);
    } else {
        CHECK(!out.detail && !check_trace(&plan, count));
    }
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native());
    CHECK(!check_replay_case(5, 3, ELISION_REPLAY_OK, -9));
    CHECK(!check_replay_case(-4, 4, ELISION_REPLAY_OK, -6));
    CHECK(!check_replay_case(5, -2, ELISION_REPLAY_OK, 0));
    CHECK(!check_replay_case(INT32_MAX, 2, ELISION_REPLAY_OVERFLOW, 0));
    CHECK(!check_replay_case(1, 96, ELISION_REPLAY_LIMIT, 0));
    return 0;
}
