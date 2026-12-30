#include "replay_export.h"
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "exact_compact:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define READ EXACT_COMPACT_REPLAY_READ
#define FAIL EXACT_COMPACT_REPLAY_READ_ERROR

int main(void)
{
    /* Release the older buffer by failure at 1 ms or cancellation at 2 ms.
     * The younger prefix changes pool offset before its next input. */
    for (int scenario = 0; scenario < 8; ++scenario) {
        int arm = scenario % 4, failed = scenario >= 4;
        struct exact_compact_replay_plan p = {0};
        struct exact_compact_replay_result out = {0};
        p.events[0] = (struct exact_compact_replay_event){0, 0, READ, 51};
        p.events[1] = (struct exact_compact_replay_event){0, 1, READ, 171};
        p.events[2] = (struct exact_compact_replay_event){failed ? 1 : 3, 0, FAIL, EIO};
        p.events[3] = (struct exact_compact_replay_event){4, 1, READ, arm == 1 ? 99 : 7};
        p.events[4] = (struct exact_compact_replay_event){4, 1, READ, 9};
        p.events[5] = (struct exact_compact_replay_event){4, 1, READ, 47};
        if (arm == 2) p.events[5] = (struct exact_compact_replay_event){4, 1, EXACT_COMPACT_REPLAY_EOF, 0};
        if (arm == 3) p.events[5] = (struct exact_compact_replay_event){4, 1, FAIL, EIO};
        p.count = 6;
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = exact_compact_replay(&p, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        const int expected[] = {171 * 256 + 47, -1, 103, EIO * 10 + 3};
        CHECK(status == EXACT_COMPACT_REPLAY_OK && out.value == expected[arm] + (failed ? EIO * 100 + 1 : 0));
        CHECK(!out.detail && !out.cleanup && p.elapsed_ms == 4 && p.closed == 3 && p.consumed == (failed ? 63u : 59u));
    }
    return 0;
}
