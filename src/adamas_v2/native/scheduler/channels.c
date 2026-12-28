/* Bounded channels use task states as their wait lists. A task has one
 * ticket even when it waits on several channels. Changing its state removes
 * all of its registrations at once. Buffered values occupy a shared word pool.
 */
static int ad_channel_valid(ad_run *r, int id) {
    if (id < 0 || id >= r->nchan || !r->channels[id].width) {
        ad_fail(r, AD_INVALID, id);
        return 0;
    }
    return 1;
}

static int ad_local_valid(ad_run *r, int dst, int width) {
    if (dst < 0 || width < 1 || width > AD_LOCALS || dst > AD_LOCALS - width) {
        ad_fail(r, AD_INVALID, dst);
        return 0;
    }
    return 1;
}

static int ad_channel_type(ad_run *r, int id, int tag, int width) {
    ad_channel *c;
    if (!ad_channel_valid(r, id)) return 0;
    c = &r->channels[id];
    if (c->tag != tag || c->width != width) {
        ad_fail(r, AD_INVALID, id);
        return 0;
    }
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

static void ad_received(ad_task *t, int arm, const int32_t *value, int width) {
    ad_copy(&t->v[t->dst], value, width);
    t->selected = arm;
    /* Each multiplexed listener has its own cursor in the frame. */
    if (t->arms > 1 && t->receive_mode != AD_RECV_MUX)
        t->rotation = (arm + 1) % t->arms;
}

static void ad_receive_closed(ad_run *r, ad_task *t, int arm, int id) {
    if (t->arms > 1) t->rotation = (arm + 1) % t->arms;
    if (t->receive_mode == AD_RECV_STRICT) {
        ad_fail(r, AD_CLOSED, id);
        return;
    }
    /* A drained listener exits without manufacturing a message or an idle tick. */
    if (t->receive_mode == AD_RECV_LISTEN)
        t->receive_mode = AD_RECV_DRAINED;
    else
        ad_copy(&t->v[t->dst], t->message, t->message_width);
    t->selected = -1;
}

static int32_t *ad_channel_at(ad_run *r, ad_channel *c, int index) {
    return &r->pool[c->offset + index * c->width];
}

static void ad_channel_push(ad_run *r, ad_channel *c, const int32_t *value) {
    int tail = (c->head + c->size) % c->capacity;
    ad_copy(ad_channel_at(r, c, tail), value, c->width);
    ++c->size;
}

/* Copy the head to the receiver before admitting a blocked sender: the
 * sender may reuse the same buffer slot immediately. */
static void ad_receive_value(ad_run *r, int id, ad_task *t, int arm) {
    ad_channel *c = &r->channels[id];
    ad_task *sender;
    if (c->size) {
        ad_received(t, arm, ad_channel_at(r, c, c->head), c->width);
        c->head = (c->head + 1) % c->capacity;
        --c->size;
        if (!c->closed && (sender = ad_sender(r, id)) != 0) {
            ad_channel_push(r, c, sender->message);
            ad_wake(r, sender);
        }
    } else {
        sender = ad_sender(r, id);
        if (!sender) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        ad_received(t, arm, sender->message, c->width);
        ad_wake(r, sender);
    }
}

#if AD_HAS_SCOPE
/* Surviving FIFOs may have been created by interleaved owners. Slide them
 * left in buffer order, preserving ring heads and every outstanding id.
 * No task keeps a pool pointer across a scheduler step. */
static void ad_release_channels(ad_run *r, int group) {
    int i, scan = r->pool_used, used;
    for (i = 0; i < r->nchan; ++i) {
        ad_channel *c = &r->channels[i];
        if (c->width && c->group == group) {
            if (c->capacity && c->offset < scan) scan = c->offset;
            c->width = 0;
        }
    }
    used = scan;
    while (scan < r->pool_used) {
        ad_channel *next = NULL;
        int words;
        for (i = 0; i < r->nchan; ++i) {
            ad_channel *c = &r->channels[i];
            if (c->width && c->capacity && c->offset >= scan &&
                (!next || c->offset < next->offset)) next = c;
        }
        if (!next) break;
        words = next->capacity * next->width;
        scan = next->offset + words;
        if (next->offset != used)
            ad_copy(&r->pool[used], &r->pool[next->offset], words);
        next->offset = used;
        used += words;
    }
    r->pool_used = used;
}
#endif

static void ad_channel_new(ad_run *r, ad_task *t, int capacity, int tag, int width, int dst) {
    ad_channel *c;
    int id, words;
    if (!ad_local_valid(r, dst, 1)) return;
    if (width < 1 || width > AD_LOCALS) {
        ad_fail(r, AD_INVALID, width);
        return;
    }
    id = r->nchan;
#if AD_HAS_SCOPE
    for (id = 0; id < r->nchan && r->channels[id].width; ++id) {}
#endif
    if (capacity < 0 || capacity > AD_CAPACITY || id >= AD_MAX_CHANNELS) {
        ad_fail(r, AD_LIMIT, capacity);
        return;
    }
    words = capacity * width;
#if AD_HAS_READ_BUFFER
    const int limit = AD_POOL_WORDS - r->read_words;
#else
    enum { limit = AD_POOL_WORDS };
#endif
    if (r->pool_used < 0 || r->pool_used > limit || words > limit - r->pool_used) {
        ad_fail(r, AD_LIMIT, words);
        return;
    }
    c = &r->channels[id];
#if AD_HAS_SCOPE
    /* Compaction copies whole rings, including unused slots. Without
     * scopes, a push writes every word before a receive can read it. */
    if (words) ad_zero(&r->pool[r->pool_used], (size_t)words * sizeof(r->pool[0]));
    c->group = t->active;
#endif
    c->capacity = capacity;
    c->head = c->size = c->closed = 0;
    c->tag = tag;
    c->width = width;
    c->offset = r->pool_used;
    r->pool_used += words;
    if (id == r->nchan) ++r->nchan;
    t->v[dst] = id;
}

static void ad_send(ad_run *r, ad_task *t, int id, int tag, int width,
                    const int32_t *value, int32_t ms, int dst) {
    ad_channel *c;
    ad_task *receiver;
    int arm = 0;
    if (!ad_channel_type(r, id, tag, width)) return;
    if (!value || ms < -1 || (ms >= 0 && !ad_local_valid(r, dst, 1))) {
        if (!value || ms < -1) ad_fail(r, AD_INVALID, dst);
        return;
    }
    c = &r->channels[id];
#if AD_HAS_SCOPE
    /* A negative type tag includes handles, even in inactive variants.
     * Check the destination group before publishing to a FIFO or waiter. */
    if (c->tag < 0 && c->group != t->active) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
#endif
    if (c->closed) {
        ad_fail(r, AD_CLOSED, id);
        return;
    }
    receiver = ad_receiver(r, id, &arm);
    if (receiver) {
        ad_received(receiver, arm, value, width);
        if (ms >= 0) t->v[dst] = 1;
        ad_wake(r, receiver);
        return;
    }
    if (c->size < c->capacity) {
        ad_channel_push(r, c, value);
        if (ms >= 0) t->v[dst] = 1;
        return;
    }
    if (ms == 0) {
        t->v[dst] = 0;
        return;
    }
    if (!ad_deadline(r, t, ms) || !ad_issue_ticket(r, t)) return;
    t->ids[0] = id;
    ad_copy(t->message, value, width);
    t->message_width = width;
    /* Store the result after copying: it may alias the input value. An
     * expired sender is resumed with false by ad_expire. */
    if (ms >= 0) t->v[dst] = 1;
    t->dst = dst;
    t->state = AD_SEND;
}

static void ad_recv(ad_run *r, ad_task *t, const int *ids, int arms, int tag,
                    int width, int dst, int32_t ms, const int32_t *fallback, int receive_mode) {
    int i, j, arm, id;
    if (!ad_local_valid(r, dst, width)) return;
    if (!ids || arms < 1 || arms > AD_ARMS || ms < -1 ||
        receive_mode < AD_RECV_STRICT || receive_mode > AD_RECV_LISTEN ||
        (receive_mode == AD_RECV_LISTEN
             ? (arms != 1 || ms == 0 || fallback)
             : (!fallback && (ms >= 0 || receive_mode == AD_RECV_OR)))) {
        ad_fail(r, AD_INVALID, arms);
        return;
    }
    /* Validate the entire choice before consuming any channel. */
    for (i = 0; i < arms; ++i) {
        if (!ad_channel_type(r, ids[i], tag, width)) return;
        for (j = 0; j < i; ++j) {
            if (ids[i] == ids[j]) {
                ad_fail(r, AD_INVALID, ids[i]);
                return;
            }
        }
    }
    t->dst = dst;
    t->arms = arms;
    t->message_width = width;
    if (fallback) ad_copy(t->message, fallback, width);
    t->receive_mode = receive_mode;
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
        ad_copy(&t->v[dst], t->message, width);
        return;
    }
    if (ms > 0 && !ad_deadline(r, t, ms)) return;
    if (!ad_issue_ticket(r, t)) return;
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
#if AD_HAS_MUX
        } else if (ad_mux_parked(t)) {
            /* Only this drained arm retires. Keep the listener's ticket. */
            t->ids[arm] = -1;
            continue;
#endif
        } else {
            ad_receive_closed(r, t, arm, id);
            if (r->error != AD_OK) return;
        }
        ad_wake(r, t);
    }
    /* A blocked send has no successful transfer after close. */
    if (ad_sender(r, id)) ad_fail(r, AD_CLOSED, id);
}
