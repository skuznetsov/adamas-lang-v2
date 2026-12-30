#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

static int check(int32_t n, int32_t extra, int status, int32_t value)
{
    struct combined_result actual = {0};
    struct combined_replay_plan plan = {0};
    struct combined_replay_result expected = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    if (combined(n, extra, &actual) != status || actual.value != value ||
        actual.detail || actual.cleanup) return 1;
    if (combined_replay(n, extra, &plan, &expected) != status ||
        expected.value != value || expected.detail || expected.cleanup) return 2;
    return heap_observed_allocations() != allocations || heap_observed_releases() != releases;
}

int main(void)
{
    /* The left leaf adds two, the right leaf triples its input. */
    if (check(7, 0, COMBINED_OK, 42)) return 1;
    if (check(-5, 0, COMBINED_OK, -6)) return 2;
    if (check(INT32_MAX, 0, COMBINED_OVERFLOW, 0)) return 3;
    if (check(INT32_MAX / 2, 0, COMBINED_OVERFLOW, 0)) return 4;
    /* The unused second argument still executes in the caller. */
    return check(7, INT32_MAX, COMBINED_OVERFLOW, 0);
}
