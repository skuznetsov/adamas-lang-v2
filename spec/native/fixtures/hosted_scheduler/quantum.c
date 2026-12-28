#include "scalar_export.h"
#include <stdio.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);
#define CHECK(test) do { if (!(test)) { fprintf(stderr, "quantum:%d: %s\n", __LINE__, #test); return 1; } } while (0)

int main(void)
{
    struct lanes_profile_result out;
    struct lanes_profile_counters *m = &out.metrics;
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    for (int n = 0; n <= 128; ++n) {
        CHECK(!lanes_profile(n, 11, &out) && out.value == 11 + 5 * n);
        CHECK(!out.detail && !out.cleanup && !m->saturated && m->completed == 2);
        CHECK(m->dispatches == m->enqueues && m->peak_ready == 2);
        CHECK(m->quantum_steps <= m->fused_steps && m->quantum_steps >= 4 * m->quantum_batches);
        CHECK(m->quantum_steps <= 2 * m->max_quantum * m->quantum_batches);
        if (n == 2) CHECK(m->max_quantum && m->max_quantum < 32);
        CHECK(m->max_quantum <= 256);
        if (n >= 85) CHECK(m->max_quantum == 256 && m->quantum_batches >= 4);
        uint64_t visits = 0;
        for (int i = 0; i < LANES_PROFILE_SITES; ++i)
            visits += m->site_hits[i];
        CHECK(visits == m->dispatches);
    }
    CHECK(lanes_profile(80, INT32_MAX - 100, &out) == LANES_PROFILE_OVERFLOW);
    CHECK(!out.value && !m->completed && m->max_quantum == 128);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    return 0;
}
