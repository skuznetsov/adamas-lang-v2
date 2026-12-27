/* Bounded channels use task states as their wait lists. A task has one
 * ticket, even when it waits on several channels. Changing its state removes
 * all of its registrations at once. */
static int ad_channel_valid(ad_run *r, int id) {
    if (id < 0 || id >= r->nchan) {
        ad_fail(r, AD_INVALID, id);
        return 0;
    }
    return 1;
}

static int ad_local_valid(ad_run *r, int dst) {
    if (dst < 0 || dst >= AD_LOCALS) {
        ad_fail(r, AD_INVALID, dst);
        return 0;
    }
    return 1;
}

static int ad_channel_ticket(ad_run *r, ad_task *t) {
    if (r->ticket == UINT64_MAX) {
        ad_fail(r, AD_LIMIT, 0);
        return 0;
    }
    t->ticket = ++r->ticket;
    return 1;
}

/* The oldest matching task wins regardless of its position in the array. */
static ad_task *ad_sender(ad_run *r, int id) {
    ad_task *best = 0;
    int i;
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
        if (t->state == AD_SEND && t->ids[0] == id &&
            (!best || t->ticket < best->ticket)) best = t;
    }
    return best;
}

static ad_task *ad_receiver(ad_run *r, int id, int *arm) {
    ad_task *best = 0;
    int i, j;
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
        if (t->state != AD_RECV || (best && t->ticket >= best->ticket)) continue;
        for (j = 0; j < t->arms; ++j) {
            if (t->ids[j] == id) {
                best = t;
                *arm = j;
                break;
            }
        }
    }
    return best;
}

static void ad_received(ad_task *t, int arm, int32_t value) {
    t->v[t->dst] = value;
    t->selected = arm;
    if (t->arms > 1) t->rotation = (arm + 1) % t->arms;
}

static void ad_receive_closed(ad_run *r, ad_task *t, int arm, int id) {
    if (t->arms > 1) t->rotation = (arm + 1) % t->arms;
    if (!t->or_closed) {
        ad_fail(r, AD_CLOSED, id);
        return;
    }
    t->v[t->dst] = t->fallback;
    t->selected = -1;
}

static void ad_channel_push(ad_channel *c, int32_t value) {
    c->buf[(c->head + c->size) % c->capacity] = value;
    ++c->size;
}

/* Consume one value. After a buffered receive, admit the oldest blocked
 * sender into the freed slot before another sender can use it. */
static void ad_receive_value(ad_run *r, int id, ad_task *t, int arm) {
    ad_channel *c = &r->channels[id];
    ad_task *sender;
    int32_t value;
    if (c->size) {
        value = c->buf[c->head];
        c->head = (c->head + 1) % c->capacity;
        --c->size;
        if (!c->closed && (sender = ad_sender(r, id)) != 0) {
            ad_channel_push(c, sender->value);
            ad_wake(r, sender);
        }
    } else {
        sender = ad_sender(r, id);
        value = sender->value;
        ad_wake(r, sender);
    }
    ad_received(t, arm, value);
}

static void ad_channel_new(ad_run *r, ad_task *t, int capacity, int dst) {
    ad_channel *c;
    int id;
    if (!ad_local_valid(r, dst)) return;
    if (capacity < 0 || capacity > AD_CAPACITY || r->nchan >= AD_MAX_CHANNELS) {
        ad_fail(r, AD_LIMIT, capacity);
        return;
    }
    id = r->nchan++;
    c = &r->channels[id];
    memset(c, 0, sizeof(*c));
    c->capacity = capacity;
    t->v[dst] = id;
}

static void ad_send(ad_run *r, ad_task *t, int id, int32_t value, int32_t ms, int dst) {
    ad_channel *c;
    ad_task *receiver;
    int arm = 0;
    if (!ad_channel_valid(r, id)) return;
    if (ms < -1 || (ms >= 0 && !ad_local(dst))) {
        ad_fail(r, AD_INVALID, dst);
        return;
    }
    /* A timed send returns true on commit. Its result is unobservable
     * while parked. Only expiry can resume that continuation with false. */
    if (ms >= 0) t->v[dst] = 1;
    c = &r->channels[id];
    if (c->closed) {
        ad_fail(r, AD_CLOSED, id);
        return;
    }
    receiver = ad_receiver(r, id, &arm);
    if (receiver) {
        ad_received(receiver, arm, value);
        ad_wake(r, receiver);
        return;
    }
    if (c->size < c->capacity) {
        ad_channel_push(c, value);
        return;
    }
    if (ms == 0) {
        t->v[dst] = 0;
        return;
    }
    if (!ad_deadline(r, t, ms) || !ad_channel_ticket(r, t)) return;
    t->ids[0] = id;
    t->value = value;
    t->dst = dst;
    t->state = AD_SEND;
}

static void ad_recv(ad_run *r, ad_task *t, const int *ids, int arms,
                    int dst, int32_t ms, int32_t fallback, int or_closed) {
    int i, j, arm, id;
    if (!ad_local_valid(r, dst)) return;
    if (!ids || arms < 1 || arms > AD_ARMS || ms < -1) {
        ad_fail(r, AD_INVALID, arms);
        return;
    }
    /* Validate the entire choice before consuming any channel. */
    for (i = 0; i < arms; ++i) {
        if (!ad_channel_valid(r, ids[i])) return;
        for (j = 0; j < i; ++j) {
            if (ids[i] == ids[j]) {
                ad_fail(r, AD_INVALID, ids[i]);
                return;
            }
        }
    }
    t->dst = dst;
    t->arms = arms;
    t->fallback = fallback;
    t->or_closed = or_closed;
    t->selected = -1;
    for (i = 0; i < arms; ++i) t->ids[i] = ids[i];
    for (i = 0; i < arms; ++i) {
        arm = (t->rotation % arms + i) % arms;
        id = t->ids[arm];
        if (r->channels[id].size || ad_sender(r, id)) {
            ad_receive_value(r, id, t, arm);
            return;
        }
        if (r->channels[id].closed) {
            ad_receive_closed(r, t, arm, id);
            return;
        }
    }
    if (ms == 0) {
        t->v[dst] = fallback;
        return;
    }
    if (ms > 0 && !ad_deadline(r, t, ms)) return;
    if (!ad_channel_ticket(r, t)) return;
    t->state = AD_RECV;
}

static void ad_close(ad_run *r, int id) {
    ad_channel *c;
    ad_task *t;
    int arm = 0;
    if (!ad_channel_valid(r, id)) return;
    c = &r->channels[id];
    if (c->closed) return;
    c->closed = 1;
    while ((t = ad_receiver(r, id, &arm)) != 0) {
        if (c->size) {
            ad_receive_value(r, id, t, arm);
        } else {
            ad_receive_closed(r, t, arm, id);
            if (r->error != AD_OK) return;
        }
        ad_wake(r, t);
    }
    /* A blocked send has no successful transfer after close. */
    if (ad_sender(r, id)) ad_fail(r, AD_CLOSED, id);
}
