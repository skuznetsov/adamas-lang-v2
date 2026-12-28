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
#include <assert.h>

static int ad_slot_access(int slot) { (void)slot; return 1; }
static void ad_step(ad_run *r, ad_task **t) { (void)r; (void)t; }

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
            r.io_waiters = 0;
            r.error = AD_OVERFLOW;
            assert(!ad_local_next(&r, r.tasks));
            r.error = AD_OK;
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
