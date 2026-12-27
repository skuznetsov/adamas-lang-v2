#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "regions:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

static int check_native(void)
{
    struct regions_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = regions(&out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == REGIONS_OK && !out.detail && !out.cleanup);
    /* The host clock can coalesce deadlines. Every region must appear once. */
    CHECK(out.value == 123 || out.value == 132 || out.value == 213 ||
          out.value == 231 || out.value == 312 || out.value == 321);
    return 0;
}

static int check_replay(void)
{
    struct regions_replay_plan plan = {0};
    struct regions_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = regions_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == REGIONS_REPLAY_OK && out.value == 231 && !out.detail && !out.cleanup);
    /* East at 1 waits for enrichment until 6. South fails at 3 while the
       handler is suspended. North finishes at 8, the last deadline. */
    CHECK(plan.elapsed_ms == 8);
    CHECK(plan.steps > 0 && plan.steps <= REGIONS_REPLAY_MAX_STEPS);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native());
    CHECK(!check_replay());
    return 0;
}
