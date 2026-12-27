#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "completions:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

static int check_native(void)
{
    struct completions_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = completions(&out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == COMPLETIONS_OK && out.value == 231 && !out.detail && !out.cleanup);
    return 0;
}

static int check_replay(void)
{
    struct completions_replay_plan plan = {0};
    struct completions_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = completions_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == COMPLETIONS_REPLAY_OK && out.value == 231 && !out.detail && !out.cleanup);
    CHECK(plan.steps > 0 && plan.steps <= COMPLETIONS_REPLAY_MAX_STEPS);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native());
    CHECK(!check_replay());
    return 0;
}
