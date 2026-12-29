/* Compare every ready ring shape with a normal wake followed by a pop.
 * No host calls are needed to construct an active watch or a stale head. */
#define AD_NO_ALLOC 1
#define AD_LOCAL_STEPS 1
#define AD_HAS_IO 1
#define AD_ADMISSION_FDS 1
#define AD_HAS_MUX_IO 0
#define AD_HAS_READ 1
#include "types.h"
#include "kernel.h"
#include "runtime.c"
#include "channels.c"
/* The synthetic span below writes both ends of the frame. */
#define AD_CHECKPOINT_FIRST 0
#define AD_CHECKPOINT_WORDS AD_LOCALS
#include <quantum.c>
#include <assert.h>

static int ad_slot_access(int slot) { (void)slot; return 1; }
static void ad_step(ad_run *r, ad_task **t) { (void)r; (void)t; }

/* A controlled private span, including a checked failure after a write.
 * Use both ends of the physical frame to catch incomplete restoration. */
static int span_calls, fail_call;
static int effect_pc = 71;
static int ad_may_span(const ad_task *t) { return t->pc < effect_pc - 1; }
static int ad_span(ad_run *r, ad_lane *lane, int limit)
{
    ad_task *t = lane->task;
    int steps = 0;
    ++span_calls;
    while (steps < limit && t->pc < effect_pc) {
        ++t->pc;
        ++steps;
        ++t->v[0];
        --t->v[AD_LOCALS - 1];
        if (t->pc == t->v[1] || span_calls == fail_call) {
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
    span_calls = 0;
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
                /* A single short lane disqualifies the entire group before
                 * anyone runs, even after a previous full commit. */
                for (int lane = 0; lane <= n; ++lane) {
                    for (int left = 0; left <= 1; ++left) {
                        r.tasks[lane].pc = effect_pc - left;
                        trial(&r, 0);
                        assert(span_calls == 0);
                        r.tasks[lane].pc -= 32;
                        trial(&r, 32);
                        assert(span_calls == r.count);
                    }
                    r.tasks[lane].pc = effect_pc - 2;
                    trial(&r, 2);
                    assert(span_calls == r.count + lane);
                    r.tasks[lane].pc = 0;
                }
                /* A failing last lane must roll back only its group.
                 * Cross every doubling and a second group at the cap. */
                effect_pc = 800;
                int committed[] = {0, 32, 96, 224, 480, 736};
                for (int j = 0; j < 6; ++j) {
                    r.tasks[n].v[1] = committed[j] + 1;
                    trial(&r, committed[j]);
                    assert(span_calls == (j + 1) * r.count);
                }
                r.tasks[n].v[1] = 0;
                /* The last peer shortens a 256-turn group by one.
                 * A fault during the final replay must undo all 255
                 * turns without touching the preceding 32 + 64 + 128. */
                r.tasks[n].pc = effect_pc - (224 + 255);
                trial(&r, 224 + 255);
                fail_call = span_calls;
                trial(&r, 224);
                assert(span_calls == fail_call);
                fail_call = 0;
                r.tasks[n].pc = 0;
                effect_pc = 71;
                /* A shorter peer limits the entire group. Even a second
                 * shrink must replay from the original checkpoint. */
                for (int q = 1; q < 32; ++q) {
                    r.tasks[n].pc = 71 - q;
                    trial(&r, q == 1 ? 0 : q);
                }
                r.tasks[n].pc = 0;
                if (n >= 2) {
                    r.tasks[1].pc = 65;
                    if (n == 3) r.tasks[2].pc = 67;
                    r.tasks[n].pc = 69;
                    trial(&r, 2);
                    assert(span_calls == r.count + n);
                    /* Force the last prefix replay to fail after a write.
                     * Every frame must still have its original checkpoint. */
                    fail_call = span_calls;
                    trial(&r, 0);
                    assert(span_calls == fail_call);
                    fail_call = 0;
                    /* A later failure cancels even the common prefix. */
                    r.tasks[n].v[1] = 71;
                    trial(&r, 0);
                    r.tasks[n].v[1] = 0;
                    for (int i = 1; i <= n; ++i) r.tasks[i].pc = 0;
                }
                /* A peer stops four turns into the second group. */
                r.tasks[n].pc = 35;
                trial(&r, 36);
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
