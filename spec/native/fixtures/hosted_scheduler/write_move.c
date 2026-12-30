#include "scalar_export.h"
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "write_move:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define READ WRITE_MOVE_REPLAY_READ
#define WRITE WRITE_MOVE_REPLAY_WRITE
#define WRITE_ERROR WRITE_MOVE_REPLAY_WRITE_ERROR

static void add(struct write_move_replay_plan *p, int ms, int slot, int op, int byte)
{
    p->events[p->count++] = (struct write_move_replay_event){ms, slot, op, byte};
}

static int has_task_at(const struct write_move_replay_plan *p, int task, uint64_t at_ms)
{
    for (int i = 0; i < p->steps; ++i)
        if (p->trace[i].task == task && p->trace[i].at_ms == at_ms) return 1;
    return 0;
}

int main(void)
{
    alarm(10);
    /* Overlap matters. After compaction a stale pointer at index five
     * reads 0xb1 instead of 0x31. A disjoint move might leave a stale
     * copy of the complete message at its previous address. */
    static const unsigned char bytes[] = {0xa0, 0xb1, 0xc2, 0xd3, 0x8a, 0x31, 0xe4, 0x5b, 0x66};
    for (int mode = 0; mode < 5; ++mode) {
        struct write_move_replay_plan p = {0};
        struct write_move_replay_result out = {0};
        for (unsigned i = 0; i < sizeof(bytes); ++i) add(&p, 0, 1, READ, bytes[i]);
        if (mode != 4) add(&p, 0, 1, WRITE, bytes[4]);
        if (mode <= 1) {
            for (int i = 5; i < 8; ++i) add(&p, 2, 1, WRITE, bytes[i]);
        } else {
            /* A cancelled or empty write must leave a future fault unused. */
            add(&p, 2, 1, WRITE_ERROR, EIO);
        }
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = write_move_replay(mode, &p, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        const int expected[] = {4, 4000, EIO * 100 + 1, 0, 0};
        const unsigned consumed[] = {0x1fff, 0x3ff, 0x7ff, 0x7ff, 0x1ff};
        const unsigned elapsed[] = {2, 1, 2, 3, 1};
        CHECK(status == (mode == 3 ? WRITE_MOVE_REPLAY_INVALID : WRITE_MOVE_REPLAY_OK));
        CHECK(out.value == expected[mode] && out.detail == (mode == 3 ? 2 : 0) && !out.cleanup);
        CHECK(p.elapsed_ms == elapsed[mode] && p.consumed == consumed[mode] && p.closed == 3);
        CHECK(has_task_at(&p, 1, 0) && has_task_at(&p, 2, 0) && has_task_at(&p, 0, 1));
        CHECK(has_task_at(&p, 2, 2) == (mode != 1 && mode != 4));
    }
    return 0;
}
