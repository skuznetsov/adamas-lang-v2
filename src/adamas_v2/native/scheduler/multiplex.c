#if AD_HAS_MUX
/* Rebuild the descriptions at each wait. Handlers can reuse message[]
 * for sends and other blocking operations between waits. */
static void ad_mux_arm(ad_task *t, int i, int kind, int slot, int meta, int width, int success)
{
    AD_M_KIND(t, i) = kind;
    AD_M_SLOT(t, i) = slot;
    AD_M_META(t, i) = meta;
    AD_M_WIDTH(t, i) = width;
    AD_M_SUCCESS(t, i) = success;
}

#if AD_HAS_TIMER
static uint64_t ad_mux_deadline(const int32_t *timer)
{
    return (uint32_t)timer[1] | ((uint64_t)(uint32_t)timer[2] << 32);
}

static void ad_mux_schedule(int32_t *timer, uint64_t now, uint64_t delta)
{
    uint64_t at = UINT64_MAX - now < delta ? UINT64_MAX : now + delta;
    timer[1] = (int32_t)(uint32_t)at;
    timer[2] = (int32_t)(at >> 32);
}
#endif

/* Publish the whole registration with a single FIFO ticket. No event
 * has been consumed or observed if a later source fails validation. */
static void ad_mux_wait(ad_run *r, ad_task *t, int arms, int turn, int dst)
{
#if AD_HAS_TIMER
    uint64_t now = 0;
#endif
    t->arms = arms;
    t->dst = dst;
    /* The listener cannot simultaneously join or transfer bytes. During
     * this wait join_id locates its rotation cursor, have counts watches,
     * and prefix receives the ready bits from a single poll. */
    t->join_id = turn;
    t->have = 0;
    t->deadline = 0;
    t->selected = -1;
    for (int i = 0; i < arms; ++i) {
        int kind = AD_M_KIND(t, i), slot = AD_M_SLOT(t, i);
        int meta = AD_M_META(t, i), width = AD_M_WIDTH(t, i), id = t->v[slot];
        t->ids[i] = -1;
        if (kind == AD_M_TASK && id == -1) continue;
        if (kind == AD_M_CHANNEL || kind == AD_M_TASK || kind == AD_M_CURSOR ||
            kind == AD_M_READ || kind == AD_M_WRITE) {
            for (int j = 0; j < i; ++j) {
                if (AD_M_KIND(t, j) != kind) continue;
                int other = AD_M_SLOT(t, j);
                if (kind == AD_M_CURSOR ? slot == other : id == t->v[other]) {
                    ad_fail(r, AD_INVALID, i);
                    return;
                }
            }
        }
        switch (kind) {
        case AD_M_CHANNEL:
            if (!ad_channel_type(r, id, meta, width) || !ad_local_valid(r, dst, width)) return;
            if (!r->channels[id].closed || r->channels[id].size) t->ids[i] = id;
            break;
#if AD_HAS_COMPLETIONS
        case AD_M_TASK:
            if (!ad_local_valid(r, dst, 1 + ad_result_words(AD_M_SUCCESS(t, i), width))) return;
            if (!ad_settlement_child(r, t, id, width)) return;
            break;
        case AD_M_CURSOR:
            for (int j = 1; j <= meta; ++j) {
                int child = t->v[slot + j];
                if (child && !ad_settlement_child(r, t, child, width)) return;
            }
            break;
#endif
#if AD_HAS_MUX_IO
        case AD_M_READ:
        case AD_M_WRITE:
            if (!ad_io_owned(r, t, id)) return;
            ++t->have;
            break;
#endif
#if AD_HAS_TIMER
        case AD_M_AFTER:
        case AD_M_EVERY:
        case AD_M_IDLE:
            if (t->v[turn] < 0 || kind == AD_M_IDLE) {
                if (!now) now = ad_now(r);
                if (r->error) return;
                ad_mux_schedule(&t->v[slot], now, (uint64_t)id * UINT64_C(1000000));
            }
            break;
#endif
        default:
            ad_fail(r, AD_INVALID, i);
            return;
        }
    }
    if (t->v[turn] < 0) t->v[turn] = 0;
    if (!ad_issue_ticket(r, t)) return;
    t->receive_mode = AD_RECV_MUX;
    t->state = AD_RECV;
#if AD_HAS_MUX_IO
    if (t->have) ad_watch_io(r, t);
#endif
}

#if AD_HAS_COMPLETIONS
static int ad_mux_terminal(ad_run *r, int id)
{
    return r->tasks[id].state == AD_DONE || r->tasks[id].state == AD_STOPPED;
}
#endif

/* Probe before poll to bound its timeout. Rescan afterwards with the
 * readiness mask from poll and commit precisely one source. Idle loses
 * ties to every real event, including an expired periodic timer. */
static int ad_mux_scan(ad_run *r, ad_task *t, uint64_t *next, int commit)
{
    uint32_t ready = t->prefix, idle = 0;
    int active = 0;
#if AD_HAS_TIMER
    uint64_t now = 0;
#else
    (void)next;
#endif
    for (int i = 0; i < t->arms; ++i) {
        int kind = AD_M_KIND(t, i), slot = AD_M_SLOT(t, i);
        int id = t->v[slot];
        uint32_t bit = UINT32_C(1) << i;
        switch (kind) {
        case AD_M_CHANNEL:
            if (t->ids[i] == -1) continue;
            if (r->channels[id].size || ad_sender(r, id)) ready |= bit;
            else if (r->channels[id].closed) continue;
            break;
#if AD_HAS_COMPLETIONS
        case AD_M_TASK:
            if (id == -1) continue;
            if (ad_mux_terminal(r, id)) ready |= bit;
            break;
        case AD_M_CURSOR:
            if (!id) continue;
            for (int j = 1; j <= AD_M_META(t, i); ++j) {
                int child = t->v[slot + j];
                if (child && ad_mux_terminal(r, child)) {
                    ready |= bit;
                    break;
                }
            }
            break;
#endif
#if AD_HAS_TIMER
        case AD_M_AFTER:
        case AD_M_EVERY:
        case AD_M_IDLE: {
            if (!id) continue;
            if (!now) now = ad_now(r);
            if (r->error) return 0;
            uint64_t at = ad_mux_deadline(&t->v[slot]);
            if (at > now) {
                if (!*next || at < *next) *next = at;
            } else if (kind == AD_M_IDLE) idle = bit;
            else ready |= bit;
            if (kind == AD_M_IDLE) continue;
            break;
        }
#endif
        }
        ++active;
    }
    if (!ready) ready = idle;
    if (active && !ready) return 0;
    if (!commit) return 1;
    if (active) {
        int i = t->v[t->join_id];
        while (!(ready & (UINT32_C(1) << i))) i = (i + 1) % t->arms;
#if AD_HAS_COMPLETIONS || AD_HAS_TIMER
        int slot = AD_M_SLOT(t, i);
#endif
        t->selected = i;
        switch (AD_M_KIND(t, i)) {
        case AD_M_CHANNEL:
            ad_receive_value(r, t->ids[i], t, i);
            break;
#if AD_HAS_COMPLETIONS
        case AD_M_TASK:
            ad_settlement_row(&r->tasks[t->v[slot]], &t->v[t->dst], AD_M_SUCCESS(t, i), AD_M_WIDTH(t, i));
            t->v[slot] = -1;
            break;
        case AD_M_CURSOR:
            if (!ad_next_completed(r, t, slot, AD_M_META(t, i), t->dst, AD_M_SUCCESS(t, i), AD_M_WIDTH(t, i))) return 0;
            break;
#endif
#if AD_HAS_TIMER
        case AD_M_AFTER:
            t->v[slot] = 0;
            break;
        case AD_M_EVERY: {
            /* Skip missed periods without shifting the original phase. */
            int32_t *timer = &t->v[slot];
            uint64_t period = (uint64_t)*timer * UINT64_C(1000000);
            ad_mux_schedule(timer, now, period - (now - ad_mux_deadline(timer)) % period);
            break;
        }
#endif
        }
    }
    ad_wake(r, t);
    return 1;
}
#endif
