/* Compare every ready ring shape with a normal wake followed by a pop.
 * No host calls are needed to construct an active watch or a stale head. */
#define AD_NO_ALLOC 1
#define AD_LOCAL_STEPS 1
#define AD_HAS_IO 1
#define AD_HAS_MUX_IO 0
#define AD_HAS_READ 1
#include "types.h"
#include "kernel.h"
#include "runtime.c"
#include "channels.c"
#include <quantum.c>
#include <assert.h>

static int ad_slot_access(int slot) { (void)slot; return 1; }
static void ad_step(ad_run *r, ad_task **t) { (void)r; (void)t; }

/* A controlled private span, including a checked failure after a write.
 * Use both ends of the physical frame to catch incomplete restoration. */
static int ad_private_pc(int pc) { return pc < 71; }
static int ad_span(ad_run *r, ad_lane *lane, int limit)
{
    ad_task *t = lane->task;
    int steps = 0;
    while (steps < limit && ad_private_pc(t->pc)) {
        ++t->pc;
        ++steps;
        ++t->v[0];
        --t->v[AD_LOCALS - 1];
        if (t->pc == t->v[1]) {
            ad_fail(r, AD_INVALID, 99);
            break;
        }
    }
    return steps;
}

static void trial(ad_run *r, int progress)
{
    ad_run before;
    memcpy(&before, r, sizeof(before));
    ad_quanta(r, r->tasks);
    for (int i = 0; i < r->count; ++i) {
        before.tasks[i].pc += progress;
        before.tasks[i].v[0] += progress;
        before.tasks[i].v[AD_LOCALS - 1] -= progress;
    }
    assert(!memcmp(r, &before, sizeof(before)));
    for (int i = 0; i < r->count; ++i) {
        r->tasks[i].pc -= progress;
        r->tasks[i].v[0] -= progress;
        r->tasks[i].v[AD_LOCALS - 1] += progress;
    }
}

int main(void)
{
    for (int head = 0; head < AD_MAX_TASKS; ++head) {
        for (int n = 0; n < AD_MAX_TASKS; ++n) {
            ad_run r = {0};
            r.count = n + 1;
            r.head = head;
            r.ready = n;
            r.tasks[0].state = AD_RUNNING;
            for (int i = 0; i < n; ++i)
                r.queue[(head + i) % AD_MAX_TASKS] = i + 1;

            r.io_waiters = UINT64_C(1) << 63;
            assert(!ad_local_next(&r, r.tasks));
            trial(&r, 0);
            r.io_waiters = 0;
            r.error = AD_OVERFLOW;
            assert(!ad_local_next(&r, r.tasks));
            trial(&r, 0);
            r.error = AD_OK;
            r.detail = 17;
            trial(&r, n && n < AD_LANES ? 71 : 0);
            if (n && n < AD_LANES) {
                /* Fail in the last lane after one completed group. */
                r.tasks[n].v[1] = 12;
                trial(&r, 8);
                r.tasks[n].v[1] = 0;
                r.tasks[n].pc = 67;
                trial(&r, 0);
                r.tasks[n].pc = 0;
                r.tasks[n].state = AD_STOPPED;
                trial(&r, 0);
                r.tasks[n].state = AD_READY;
                int last = (head + n - 1) % AD_MAX_TASKS;
                r.queue[last] = n - 1;
                trial(&r, 0);
                r.queue[last] = n;
            }
            if (n) {
                r.tasks[1].state = AD_STOPPED;
                assert(!ad_local_next(&r, r.tasks));
                r.tasks[1].state = AD_READY;
            }
            assert(r.head == head && r.ready == n && r.tasks[0].state == AD_RUNNING);

            ad_run ref = r;
            ad_wake(&ref, ref.tasks);
            int next = ref.queue[ref.head];
            ref.head = (ref.head + 1) % AD_MAX_TASKS;
            --ref.ready;
            ref.tasks[next].state = AD_RUNNING;

            assert(ad_local_next(&r, r.tasks) == &r.tasks[next]);
            assert(!r.error && r.ready == ref.ready);
            for (int i = 0; i < r.count; ++i)
                assert(r.tasks[i].state == ref.tasks[i].state);
            for (int i = 0; i < n; ++i)
                assert(r.queue[(r.head + i) % AD_MAX_TASKS] == ref.queue[(ref.head + i) % AD_MAX_TASKS]);
        }
    }
    return 0;
}
