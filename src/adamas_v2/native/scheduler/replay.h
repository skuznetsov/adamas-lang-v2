/* Scripted host for the same FIFO dispatcher, I/O progress and expiry code.
 * The caller owns the immutable input prefix and the output trace. Nothing
 * here retains a pointer or consults the host clock, fd table or allocator. */
#define AD_ERROR(result) ((int)-(result))
_Static_assert(AD_REPLAY_MAX_EVENTS <= 64 && AD_MAX_FDS <= 64, "replay bitmap width");

/* Keep these pure predicates inside the protected caller. At -O0 a
 * standalone predicate can reuse the first stack guard across its body. */
static inline __attribute__((always_inline)) int ad_replay_read_event(int op)
{
    return op == AD_REPLAY_READ || op == AD_REPLAY_EOF || op == AD_REPLAY_READ_ERROR;
}

static inline __attribute__((always_inline)) int ad_replay_write_event(int op)
{
    return op == AD_REPLAY_WRITE || op == AD_REPLAY_WRITE_ERROR;
}

static inline __attribute__((always_inline)) int ad_replay_error_event(int op)
{
    return op == AD_REPLAY_READ_ERROR || op == AD_REPLAY_WRITE_ERROR;
}

static int ad_replay_admit(ad_run *r, int nslots)
{
    struct AD_PLAN *p = r->plan;
    uint64_t ended = 0;
    int i;
    p->elapsed_ms = p->consumed = p->closed = 0;
    p->steps = 0;
    if (p->count < 0 || p->count > AD_REPLAY_MAX_EVENTS || nslots < 0 || nslots > AD_MAX_FDS) {
        ad_fail(r, AD_INVALID, p->count);
        return 0;
    }
    for (i = 0; i < p->count; ++i) {
        const struct AD_EVENT *e = &p->events[i];
        int read_event = ad_replay_read_event(e->op);
        int write_event = ad_replay_write_event(e->op);
        int error_event = ad_replay_error_event(e->op);
        if (e->at_ms < 0 || (i && e->at_ms < p->events[i - 1].at_ms) ||
            e->slot < 0 || e->slot >= nslots ||
            !(read_event || write_event) ||
            (error_event ? (e->byte <= 0 || e->byte == EINTR || e->byte == EAGAIN || e->byte == EWOULDBLOCK) :
                           (e->byte < 0 || e->byte > 255)) ||
            (e->op == AD_REPLAY_EOF && e->byte) ||
            !(ad_slot_access(e->slot) & (write_event ? 2 : 1)) ||
            (read_event && (ended & (UINT64_C(1) << e->slot)))) {
            ad_fail(r, AD_INVALID, i);
            return 0;
        }
        if (e->op == AD_REPLAY_EOF) ended |= UINT64_C(1) << e->slot;
    }
    r->nfds = nslots;
    for (i = 0; i < nslots; ++i) {
        r->fds[i] = i;
        r->owners[i] = 0;
    }
    return 1;
}

static int ad_replay_dispatch(ad_run *r, int id)
{
    struct AD_PLAN *p = r->plan;
    if (p->steps >= AD_REPLAY_MAX_STEPS) {
        ad_fail(r, AD_LIMIT, p->steps);
        return 0;
    }
    p->trace[p->steps].at_ms = p->elapsed_ms;
    p->trace[p->steps].task = id;
    p->trace[p->steps].pc = r->tasks[id].pc;
    ++p->steps;
    return 1;
}

/* Preserve FIFO per slot and direction. An unused or cancelled arm never
 * holds back an unrelated event. Poll observes readiness without consuming. */
static int ad_replay_next(const struct AD_PLAN *p, int slot, int writing)
{
    int i;
    for (i = 0; i < p->count; ++i) {
        const struct AD_EVENT *e = &p->events[i];
        if (!(p->consumed & (UINT64_C(1) << i)) &&
            e->slot == slot && (writing ? ad_replay_write_event(e->op) : ad_replay_read_event(e->op)))
            return i;
    }
    return -1;
}

static ssize_t ad_replay_transfer(ad_run *r, int slot, unsigned char *in, const unsigned char *out)
{
    struct AD_PLAN *p = r->plan;
    int i;
    if (in && (r->eof & (UINT64_C(1) << slot))) return 0;
    i = ad_replay_next(p, slot, out != NULL);
    if (i < 0 || (uint64_t)p->events[i].at_ms > p->elapsed_ms) return -EAGAIN;
    const struct AD_EVENT *e = &p->events[i];
    if (ad_replay_error_event(e->op)) {
        p->consumed |= UINT64_C(1) << i;
        return -(ssize_t)e->byte;
    }
    if (out && *out != e->byte) {
        ad_fail(r, AD_INVALID, i);
        return -EIO;
    }
    p->consumed |= UINT64_C(1) << i;
    if (e->op == AD_REPLAY_EOF) {
        r->eof |= UINT64_C(1) << slot;
        return 0;
    }
    if (in) *in = (unsigned char)e->byte;
    return 1;
}

#if AD_HAS_READ_BUFFER
/* One host read may consume the ready prefix only. Leave a trailing EOF or
 * fault observable on the next attempt, even when it shares the last timestamp. */
static ssize_t ad_replay_read_into(ad_run *r, int slot, unsigned char *data, int limit)
{
    struct AD_PLAN *p = r->plan;
    int n = 0, i;
    if (r->eof & (UINT64_C(1) << slot)) return 0;
    for (i = 0; i < p->count && n < limit; ++i) {
        const struct AD_EVENT *e = &p->events[i];
        if ((uint64_t)e->at_ms > p->elapsed_ms) break;
        if (e->slot != slot || ad_replay_write_event(e->op) || (p->consumed & (UINT64_C(1) << i))) continue;
        if (e->op == AD_REPLAY_EOF || e->op == AD_REPLAY_READ_ERROR) {
            if (n) break;
            return ad_replay_transfer(r, slot, data, NULL);
        }
        data[n++] = (unsigned char)e->byte;
        p->consumed |= UINT64_C(1) << i;
    }
    return n ? n : -EAGAIN;
}
#endif

#if AD_HAS_WRITE_ALL
/* Match one ready prefix per write. A later fault belongs to the next
 * attempt. A bad expectation belongs to the plan, never to WriteError. */
static ssize_t ad_replay_write_all(ad_run *r, int slot, const unsigned char *data, int limit)
{
    struct AD_PLAN *p = r->plan;
    int n = 0, i;
    for (i = 0; i < p->count && n < limit; ++i) {
        const struct AD_EVENT *e = &p->events[i];
        if ((uint64_t)e->at_ms > p->elapsed_ms) break;
        if (e->slot != slot || !ad_replay_write_event(e->op) || (p->consumed & (UINT64_C(1) << i))) continue;
        if (e->op == AD_REPLAY_WRITE_ERROR) {
            if (n) break;
            return ad_replay_transfer(r, slot, NULL, data);
        }
        if (data[n] != e->byte) {
            ad_fail(r, AD_INVALID, i);
            return -EIO;
        }
        p->consumed |= UINT64_C(1) << i;
        ++n;
    }
    return n ? n : -EAGAIN;
}
#endif

static int ad_replay_poll(ad_run *r, struct pollfd *watches, int count, int ms)
{
    struct AD_PLAN *p = r->plan;
    uint64_t until = ms < 0 ? UINT64_MAX : p->elapsed_ms + (uint64_t)ms;
    int n = 0, i;
    for (i = 0; i < count; ++i) {
        int writing = (watches[i].events & POLLOUT) != 0;
        int index;
        if (!writing && (r->eof & (UINT64_C(1) << watches[i].fd))) {
            until = p->elapsed_ms;
            continue;
        }
        index = ad_replay_next(p, watches[i].fd, writing);
        if (index >= 0 && (uint64_t)p->events[index].at_ms < until)
            until = (uint64_t)p->events[index].at_ms;
    }
    if (until == UINT64_MAX) {
        ad_fail(r, AD_DEADLOCK, 0);
        return 0;
    }
    if (until > p->elapsed_ms) p->elapsed_ms = until;
    for (i = 0; i < count; ++i) {
        int writing = (watches[i].events & POLLOUT) != 0;
        int index;
        if (!writing && (r->eof & (UINT64_C(1) << watches[i].fd))) {
            watches[i].revents = watches[i].events;
            ++n;
            continue;
        }
        index = ad_replay_next(p, watches[i].fd, writing);
        if (index >= 0 && (uint64_t)p->events[index].at_ms <= p->elapsed_ms) {
            watches[i].revents = watches[i].events;
            ++n;
        }
    }
    return n;
}
