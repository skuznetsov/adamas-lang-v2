#include "scalar_export.h"
#include "replay_export.h"
#include <limits.h>
#include <stdint.h>
#include <stdio.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "module_record_await:%d: %s\n", __LINE__, #test); \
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
    {7, MODULE_RECORD_AWAIT_OK, 2843, 3, 1},
    {-5, MODULE_RECORD_AWAIT_OK, 495, 3, 1},
    {0, MODULE_RECORD_AWAIT_OK, 3000, 3, 1},
    {1, MODULE_RECORD_AWAIT_OK, 2235, 2, 1},
    {1073741822, MODULE_RECORD_AWAIT_OVERFLOW, 0, 3, 0},
    {INT32_MAX, MODULE_RECORD_AWAIT_OVERFLOW, 0, 3, 0},
};

static int check_native(const struct test_case *test)
{
    struct module_record_await_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = module_record_await(test->input, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == test->expected_status);
    CHECK(out.value == test->expected_value && !out.detail && !out.cleanup);
    return 0;
}

static int check_trace(const struct module_record_await_replay_plan *plan,
                       int expected_workers, int sibling_settles)
{
    int32_t task_ids[3] = {-1, -1, -1};
    int first[3] = {-1, -1, -1};
    int last[3] = {-1, -1, -1};
    int distinct = 0;

    CHECK(plan->steps > 0 && plan->steps <= MODULE_RECORD_AWAIT_REPLAY_MAX_STEPS);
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

    /* Root starts the blocked sibling before the leaf; worker overflow cancels it. */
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
    struct module_record_await_replay_plan plan = {0};
    struct module_record_await_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = module_record_await_replay(test->input, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    if (test->expected_status == MODULE_RECORD_AWAIT_OK)
        CHECK(status == MODULE_RECORD_AWAIT_REPLAY_OK);
    else
        CHECK(status == MODULE_RECORD_AWAIT_REPLAY_OVERFLOW);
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
