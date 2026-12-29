/* Every member of the runnable FIFO must advance by the same number of
 * frame-local turns. No queue or task state changes during a trial. */
enum { AD_LANES = 4, AD_QUANTUM = 256 };
_Static_assert(AD_CHECKPOINT_FIRST >= 0 && AD_CHECKPOINT_WORDS >= 0 &&
               AD_CHECKPOINT_FIRST + AD_CHECKPOINT_WORDS <= AD_LOCALS,
               "checkpoint must fit the task frame");
#ifdef AD_REGION_PC
_Static_assert(AD_LOW_FIRST >= AD_CHECKPOINT_FIRST && AD_HIGH_FIRST >= AD_CHECKPOINT_FIRST &&
               AD_LOW_FIRST + AD_LOW_WORDS <= AD_CHECKPOINT_FIRST + AD_CHECKPOINT_WORDS &&
               AD_HIGH_FIRST + AD_HIGH_WORDS <= AD_CHECKPOINT_FIRST + AD_CHECKPOINT_WORDS &&
               AD_LOW_WORDS > 0 && AD_HIGH_WORDS > 0,
               "private ranges must fit the program checkpoint");
enum { AD_SAVED_WORDS = AD_LOW_WORDS > AD_HIGH_WORDS ? AD_LOW_WORDS : AD_HIGH_WORDS };
#else
enum { AD_SAVED_WORDS = AD_CHECKPOINT_WORDS ? AD_CHECKPOINT_WORDS : 1 };
#endif
typedef struct {
    ad_task *task;
    int pc;
    int32_t v[AD_SAVED_WORDS];
#if AD_PROFILE
    int trace[AD_QUANTUM];
#endif
} ad_lane;

static int ad_span(ad_run *r, ad_lane *lane, int limit);
static int ad_may_span(const ad_task *t);

static void ad_save_lane(ad_lane *lane)
{
    ad_task *t = lane->task;
    lane->pc = t->pc;
    /* The stack checkpoint and the live frame are disjoint. */
#ifdef AD_REGION_PC
    if (lane->pc >= AD_REGION_PC) {
        for (int j = 0; j < AD_HIGH_WORDS; ++j) lane->v[j] = t->v[AD_HIGH_FIRST + j];
    } else {
        /* Opposite directions keep LLVM from merging the two
         * constant tails into an indexed copy on arm64. */
        for (int j = AD_LOW_WORDS - 1; j >= 0; --j) lane->v[j] = t->v[AD_LOW_FIRST + j];
    }
#else
    for (int j = 0; j < AD_CHECKPOINT_WORDS; ++j) lane->v[j] = t->v[AD_CHECKPOINT_FIRST + j];
#endif
}

static void ad_restore_lane(const ad_lane *lane)
{
    ad_task *t = lane->task;
    t->pc = lane->pc;
#ifdef AD_REGION_PC
    if (lane->pc >= AD_REGION_PC) {
        for (int j = 0; j < AD_HIGH_WORDS; ++j) t->v[AD_HIGH_FIRST + j] = lane->v[j];
    } else {
        for (int j = 0; j < AD_LOW_WORDS; ++j) t->v[AD_LOW_FIRST + j] = lane->v[j];
    }
#else
    for (int j = 0; j < AD_CHECKPOINT_WORDS; ++j) t->v[AD_CHECKPOINT_FIRST + j] = lane->v[j];
#endif
}

#if AD_IO_SPAN && AD_REACTOR
/* The sole ready head can try a bounded private prefix before the sample.
 * A parked transfer can only touch its own frame. No effect, failure or
 * dispatch of another task may observe the trial. An empty sample commits
 * whole FIFO rotations. Every other result belongs to the original head. */
static int ad_io_turns(ad_run *r)
{
    ad_task *t = &r->tasks[r->queue[r->head]];
    if (r->reactor.fd < 0 || !ad_may_span(t)) {
        ad_poll(r, 0, 1);
        return 0;
    }
    ad_lane lane;
    lane.task = t;
    ad_save_lane(&lane);
    int detail = r->detail;
    int steps = ad_span(r, &lane, 16);
    if (r->error || steps < 2) {
        ad_restore_lane(&lane);
        r->error = AD_OK;
        r->detail = detail;
        ad_poll(r, 0, 1);
        return 0;
    }
#if AD_PROFILE
    uint64_t calls = r->metrics->poll_calls, useful = r->metrics->nonblocking_useful;
#endif
    if (!ad_poll(r, 0, 1)) {
        /* Preparation can fail before the kernel is asked to wait. */
        AD_COUNT(nonblocking_validations, r->metrics->poll_calls != calls);
        AD_COUNT(nonblocking_validation_useful, r->metrics->nonblocking_useful != useful);
        /* Keep the sample, including partial transfers and first failure. */
        ad_restore_lane(&lane);
        return 0;
    }
#if AD_PROFILE
    AD_COUNT(nonblocking_validations, 1);
    AD_COUNT(nonblocking_commits, 1);
    AD_COUNT(nonblocking_committed_steps, steps);
    AD_COUNT(enqueues, steps);
    AD_COUNT(dispatches, steps);
    AD_COUNT(fused_steps, steps - 1);
    if (t == r->tasks) AD_COUNT(root_dispatches, steps);
    for (int i = 0; i < steps; ++i) AD_COUNT(site_hits[lane.trace[i]], 1);
#endif
    return 1;
}
#endif

static void ad_quanta(ad_run *r, ad_task *current)
{
    if (!r->ready || r->ready >= AD_LANES || r->error || !ad_local_allowed(r))
        return;
    /* Inline just the PC lookup. Keep the two admission helpers
     * visible to the allocation check before optimization. */
    [[clang::always_inline]] if (!ad_may_span(current))
        return;
    ad_lane lanes[AD_LANES];
    int count = r->ready + 1;
    lanes[0].task = current;
    uint64_t seen = UINT64_C(1) << (current - r->tasks);
    for (int i = 1; i < count; ++i) {
        int id = r->queue[(r->head + i - 1) % AD_MAX_TASKS];
        if ((unsigned)id >= AD_MAX_TASKS || id >= r->count || (seen & (UINT64_C(1) << id)))
            return;
        ad_task *peer = &r->tasks[id];
        [[clang::always_inline]] if (peer->state != AD_READY || !ad_may_span(peer))
            return;
        seen |= UINT64_C(1) << id;
        lanes[i].task = peer;
    }

    /* Share a checkpoint across 32 turns initially. Only complete
     * rounds justify a larger probe. A short group ends this streak. */
    int limit = 32;
    for (;;) {
        int detail = r->detail;
        int q = limit;
        int longer = 0, touched = 0;
        for (int i = 0; i < count; ++i) {
            ad_lane *lane = &lanes[i];
            ad_save_lane(lane);
            int steps = ad_span(r, lane, q);
            touched = i + 1;
            if (r->error || steps < 2) goto rollback;
            if (steps < q) {
                q = steps;
                longer = i;
            }
        }
        /* Only lanes before the last decrease advanced past q. Wait for
         * the final minimum so each longer lane runs at most twice. */
        for (int i = 0; i < longer; ++i) {
            ad_restore_lane(&lanes[i]);
            if (ad_span(r, &lanes[i], q) != q || r->error) goto rollback;
        }
        /* q complete rounds return to the same running task and logical
         * FIFO. The entry dispatch was counted before the first round. */
#if AD_PROFILE
        AD_COUNT(quantum_batches, 1);
        AD_COUNT(quantum_steps, count * q);
        if ((uint64_t)q > r->metrics->max_quantum) r->metrics->max_quantum = (uint64_t)q;
        AD_COUNT(enqueues, count * q);
        AD_COUNT(fused_steps, count * q);
        AD_COUNT(dispatches, count * q);
        if (seen & 1) AD_COUNT(root_dispatches, q);
        for (int i = 0; i < count; ++i)
            for (int j = (i == 0); j < q; ++j)
                AD_COUNT(site_hits[lanes[i].trace[j]], 1);
        if ((unsigned)current->pc < AD_SITES) AD_COUNT(site_hits[current->pc], 1);
#endif
        if (q < limit) return;
        /* The FIFO is unchanged, but each lane now has a new PC and
         * frame. Reject a short next group before any new checkpoint. */
        for (int i = 0; i < count; ++i)
            [[clang::always_inline]] if (!ad_may_span(lanes[i].task)) return;
        if (limit < AD_QUANTUM) limit *= 2;
        continue;

rollback:
        /* A later lane may cancel this task or fail first. Restore even
         * a destination written by a failing builtin. The ordinary FIFO
         * must discover the first visible event. */
        for (int i = 0; i < touched; ++i) ad_restore_lane(&lanes[i]);
        r->error = AD_OK;
        r->detail = detail;
        return;
    }
}
