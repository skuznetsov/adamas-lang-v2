#include "scalar_export.h"
#include "replay_export.h"
#include <limits.h>
#include <stdint.h>
#include <stdio.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "typed_elision:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

struct test_case {
    int32_t input;
    int32_t expected_status;
    int32_t expected_value;
    int expected_workers;
    int sibling_settles;
};

static const struct test_case cases[] = {
    {41, TYPED_ELISION_OK, 1128, 3, 1},
    {-73, TYPED_ELISION_OK, -6373, 3, 1},
    {0, TYPED_ELISION_OK, 3000, 3, 1},
    {1, TYPED_ELISION_OK, 1124, 2, 1},
    {1073741822, TYPED_ELISION_OVERFLOW, 0, 3, 0},
    {INT32_MAX, TYPED_ELISION_OVERFLOW, 0, 3, 0},
};

static int check_native(const struct test_case *test)
{
    struct typed_elision_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = typed_elision(test->input, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == test->expected_status);
    CHECK(out.value == test->expected_value && !out.detail && !out.cleanup);
    return 0;
}

static int check_trace(const struct typed_elision_replay_plan *plan,
                       int expected_workers, int sibling_settles)
{
    int32_t task_ids[3] = {-1, -1, -1};
    int first[3] = {-1, -1, -1};
    int last[3] = {-1, -1, -1};
    int distinct = 0;

    CHECK(plan->steps > 0 && plan->steps <= TYPED_ELISION_REPLAY_MAX_STEPS);
    for (int i = 0; i < plan->steps; ++i) {
        int32_t task = plan->trace[i].task;
        CHECK(!plan->trace[i].at_ms);
        if (!task)
            continue;
        int slot = 0;
        while (slot < distinct && task_ids[slot] != task)
            ++slot;
        if (slot == distinct) {
            CHECK(distinct < 3);
            task_ids[distinct] = task;
            first[distinct] = i;
            ++distinct;
        }
        last[slot] = i;
    }

    /* The sibling blocks first while forward runs; leaf also runs except on
       Earlier's pre-scope failure. The root releases and joins the sibling
       after forward settles. */
    CHECK(distinct == expected_workers);
    CHECK(first[0] < first[1]);
    if (expected_workers == 3)
        CHECK(first[1] < first[2]);
    if (sibling_settles)
        CHECK(last[0] > last[1]);
    else
        CHECK(last[0] < last[1]);
    return 0;
}

static int check_replay(const struct test_case *test)
{
    struct typed_elision_replay_plan plan = {0};
    struct typed_elision_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = typed_elision_replay(test->input, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    if (test->expected_status == TYPED_ELISION_OK)
        CHECK(status == TYPED_ELISION_REPLAY_OK);
    else
        CHECK(status == TYPED_ELISION_REPLAY_OVERFLOW);
    CHECK(out.value == test->expected_value && !out.detail && !out.cleanup);
    CHECK(!plan.elapsed_ms && !plan.count && !plan.consumed && !plan.closed);
    CHECK(!check_trace(&plan, test->expected_workers, test->sibling_settles));
    return 0;
}

int main(void)
{
    for (int round = 0; round < 12; ++round) {
        for (unsigned i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
            CHECK(!check_native(&cases[i]));
            CHECK(!check_replay(&cases[i]));
        }
    }
    return 0;
}
