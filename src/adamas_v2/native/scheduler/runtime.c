/* Cooperative scheduler. The generated translation unit supplies ad_step.
 * A run owns its queues, task slots and descriptors. Task slots never recycle.
 */

/* The closed execution path must stay independent of compiler-emitted
 * libc helpers, including at -O0. Task slots are never recycled. */
_Static_assert(sizeof(ad_run) <= 65536, "scheduler run exceeds the stack storage budget");
static void ad_zero(void *data, size_t bytes)
{
#if AD_NO_ALLOC
    volatile unsigned char *p = data;
    while (bytes--) *p++ = 0;
#else
    memset(data, 0, bytes);
#endif
}

static void ad_fail(ad_run *r, int error, int detail)
{
    if (r->error == AD_OK) {
        r->error = error;
        r->detail = detail;
    }
}

static int ad_local(int dst)
{
    return dst >= 0 && dst < AD_LOCALS;
}

static void ad_wake(ad_run *r, ad_task *t)
{
    if (t->state == AD_READY || t->state == AD_DONE || t->state == AD_STOPPED)
        return;
    if (r->ready >= AD_MAX_TASKS) {
        ad_fail(r, AD_LIMIT, 0);
        return;
    }
    t->state = AD_READY;
    t->deadline = 0;
    r->queue[(r->head + r->ready) % AD_MAX_TASKS] = (int)(t - r->tasks);
    ++r->ready;
}

#if AD_NO_ALLOC
/* A zero-duration operation is resolved before it can park. */
static int ad_deadline(ad_run *r, ad_task *t, int32_t ms)
{
    if (ms != -1) {
        ad_fail(r, AD_INVALID, 0);
        return 0;
    }
    t->deadline = 0;
    return 1;
}

static void ad_drop_fd(ad_run *r, ad_task *t)
{
    (void)r;
    (void)t;
}
#else
static uint64_t ad_now(ad_run *r)
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (now == 0)
        ad_fail(r, AD_CLOCK, errno);
    return now;
}

static int ad_deadline(ad_run *r, ad_task *t, int32_t ms)
{
    uint64_t now, delta;
    if (ms < -1) {
        ad_fail(r, AD_INVALID, 0);
        return 0;
    }
    if (ms == -1) {
        t->deadline = 0;
        return 1;
    }
    now = ad_now(r);
    if (r->error != AD_OK)
        return 0;
    delta = (uint64_t)ms * UINT64_C(1000000);
    t->deadline = UINT64_MAX - now < delta ? UINT64_MAX : now + delta;
    return 1;
}

/* Remove ownership before close. A failed close must never be retried since
 * the descriptor number may already have been reused by the operating system.
 */
static void ad_drop_fd(ad_run *r, ad_task *t)
{
    int i, id = (int)(t - r->tasks);
    t->read_id = -1;
    for (i = 0; i < r->nfds; ++i) {
        int fd;
        if (r->owners[i] != id)
            continue;
        fd = r->fds[i];
        r->owners[i] = -1;
        r->fds[i] = -1;
        if (fd >= 0 && close(fd) < 0) {
            int e = errno;
            if (!r->cleanup)
                r->cleanup = e;
            ad_fail(r, AD_CLOSE, e);
        }
    }
}

#endif

static void ad_spawn(ad_run *r, ad_task *t, int pc, int dst, uint64_t move_mask)
{
    ad_task *child;
    int i, id, owner = (int)(t - r->tasks);
    if (!ad_local(dst)) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    /* Validate the complete move before changing ownership. */
    for (i = 0; i < AD_MAX_FDS; ++i) {
        if ((move_mask & (UINT64_C(1) << i)) &&
            (i >= r->nfds || r->owners[i] != owner || r->fds[i] < 0)) {
            ad_fail(r, AD_INVALID, i);
            return;
        }
    }
    if (r->count >= AD_MAX_TASKS) {
        ad_fail(r, AD_LIMIT, 0);
        return;
    }
    id = r->count++;
    child = &r->tasks[id];
    ad_copy(child->v, t->v, AD_LOCALS);
    child->pc = pc;
    child->read_id = -1;
    child->selected = -1;
    for (i = 0; i < r->nfds; ++i)
        if (move_mask & (UINT64_C(1) << i))
            r->owners[i] = id;
    child->state = AD_RUNNING;
    t->v[dst] = id;
    ad_wake(r, child);
}

static void ad_finish(ad_run *r, ad_task *t, int32_t result)
{
    int i, id = (int)(t - r->tasks);
    t->result = result;
    t->state = AD_DONE;
    t->deadline = 0;
    ad_drop_fd(r, t);
    for (i = 0; i < r->count; ++i) {
        ad_task *waiter = &r->tasks[i];
        if (waiter->state == AD_JOIN && waiter->join_id == id) {
            waiter->v[waiter->dst] = result;
            ad_wake(r, waiter);
        }
    }
}

static void ad_join(ad_run *r, ad_task *t, int id, int dst, int32_t ms, int32_t fallback)
{
    ad_task *target;
    if (id < 0 || id >= r->count || id == (int)(t - r->tasks) ||
        !ad_local(dst) || ms < -1) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    target = &r->tasks[id];
    if (target->state == AD_DONE) {
        t->v[dst] = target->result;
    } else if (target->state == AD_STOPPED) {
        ad_fail(r, AD_CANCELLED, id);
    } else if (ms == 0) {
        t->v[dst] = fallback;
    } else {
        if (!ad_deadline(r, t, ms))
            return;
        t->fallback = fallback;
        t->dst = dst;
        t->join_id = id;
        t->state = AD_JOIN;
    }
}

static void ad_cancel(ad_run *r, ad_task *t, int id)
{
    ad_task *target;
    int i;
    (void)t;
    if (id < 0 || id >= r->count) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    target = &r->tasks[id];
    if (target->state == AD_DONE || target->state == AD_STOPPED)
        return;
    target->state = AD_STOPPED;
    target->deadline = 0;
    ad_drop_fd(r, target);
    for (i = 0; i < r->count; ++i) {
        ad_task *waiter = &r->tasks[i];
        if (waiter->state == AD_JOIN && waiter->join_id == id) {
            ad_fail(r, AD_CANCELLED, id);
            break;
        }
    }
}

#if AD_NO_ALLOC
static uint64_t ad_expire(ad_run *r) { (void)r; return 0; }
static void ad_poll(ad_run *r, uint64_t next) { (void)r; (void)next; }
#else
static void ad_sleep(ad_run *r, ad_task *t, int32_t ms)
{
    if (ms < 0) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    if (ad_deadline(r, t, ms))
        t->state = AD_SLEEP;
}

/* One nonblocking read per attempt keeps a busy descriptor from starving
 * other tasks. A partially read value remains owned by this task.
 */
static void ad_lost_fd(ad_run *r, int id)
{
    /* The number may already have been reused. Never close it. */
    r->fds[id] = -1;
    r->owners[id] = -1;
    ad_fail(r, AD_LOST, EBADF);
}

static void ad_read_progress(ad_run *r, ad_task *t)
{
    unsigned char bytes[3];
    ssize_t n;
    int i, id = t->read_id;
    if (id < 0 || id >= r->nfds || r->owners[id] != (int)(t - r->tasks) ||
        r->fds[id] < 0) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    n = read(r->fds[id], bytes, (size_t)(t->width - t->have));
    if (n < 0) {
        int e = errno;
        if (e == EINTR || e == EAGAIN || e == EWOULDBLOCK)
            return;
        if (e == EBADF) {
            ad_lost_fd(r, id);
        } else {
            ad_fail(r, AD_IO, e);
        }
        return;
    }
    if (n == 0) {
        if (t->have) {
            ad_fail(r, AD_SHORT, t->have);
        } else {
            t->v[t->dst] = -1;
            t->read_id = -1;
            ad_wake(r, t);
        }
        return;
    }
    if (n > t->width - t->have) {
        ad_fail(r, AD_IO, EIO);
        return;
    }
    for (i = 0; i < n; ++i) {
        t->prefix = (t->prefix << 8) | bytes[i];
        ++t->have;
    }
    if (t->have == t->width) {
        t->v[t->dst] = (int32_t)t->prefix;
        t->read_id = -1;
        ad_wake(r, t);
    }
}

static void ad_read(ad_run *r, ad_task *t, int id, int width, int dst)
{
    if (id < 0 || id >= r->nfds || r->owners[id] != (int)(t - r->tasks) ||
        r->fds[id] < 0 || width < 1 || width > 3 || !ad_local(dst)) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    t->read_id = id;
    t->width = width;
    t->dst = dst;
    t->have = 0;
    t->prefix = 0;
    t->state = AD_READ;
    ad_read_progress(r, t);
}

/* Expire timers before service and before each dispatch. The nearest deadline
 * is absolute, so interruptions and ready tasks cannot extend a timeout.
 */
static uint64_t ad_expire(ad_run *r)
{
    uint64_t now = 0, next = 0;
    int i;
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
        if ((t->state != AD_SLEEP && t->state != AD_RECV &&
             t->state != AD_SEND && t->state != AD_JOIN) || !t->deadline)
            continue;
        if (!now) {
            now = ad_now(r);
            if (!now)
                return 0;
        }
        if (t->deadline <= now) {
            if (t->state == AD_RECV) {
                ad_copy(&t->v[t->dst], t->message, t->message_width);
                t->selected = -1;
            } else if (t->state == AD_JOIN) {
                t->v[t->dst] = t->fallback;
            } else if (t->state == AD_SEND) {
                t->v[t->dst] = 0;
            }
            ad_wake(r, t);
        } else if (!next || t->deadline < next) {
            next = t->deadline;
        }
    }
    return next;
}

/* Always poll descriptors while tasks are runnable, with a zero timeout.
 * Only an empty ready queue permits a blocking poll. EINTR returns to the
 * scheduler to recompute the absolute deadline and service other work.
 */
static void ad_poll(ad_run *r, uint64_t next)
{
    struct pollfd watches[AD_MAX_TASKS];
    int ids[AD_MAX_TASKS];
    int n = 0, i, ms = 0, rc;
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
        if (t->state == AD_READ) {
            int id = t->read_id;
            if (id < 0 || id >= r->nfds || r->owners[id] != i ||
                r->fds[id] < 0) {
                ad_fail(r, AD_INVALID, id);
                return;
            }
            watches[n].fd = r->fds[id];
            watches[n].events = POLLIN;
            watches[n].revents = 0;
            ids[n++] = i;
        }
    }
    if (!r->ready) {
        if (next) {
            uint64_t now = ad_now(r), delta, rounded;
            if (!now)
                return;
            delta = next > now ? next - now : 0;
            rounded = delta / UINT64_C(1000000) +
                      (delta % UINT64_C(1000000) != 0);
            ms = rounded > INT_MAX ? INT_MAX : (int)rounded;
        } else {
            ms = -1;
        }
    }
    if (!n && ms == 0)
        return;
    rc = poll(n ? watches : NULL, (nfds_t)n, ms);
    if (rc < 0) {
        if (errno != EINTR)
            ad_fail(r, AD_IO, errno);
        return;
    }
    if (!rc)
        return;
    /* Invalidate every lost number before handling any other event.
     * Another watch may fail in this batch, and cleanup must never close a
     * number that POLLNVAL has shown no longer belongs to the run.
     */
    for (i = 0; i < n; ++i) {
        ad_task *t = &r->tasks[ids[i]];
        if (watches[i].revents & POLLNVAL)
            ad_lost_fd(r, t->read_id);
    }
    for (i = 0; i < n && r->error == AD_OK; ++i) {
        ad_task *t = &r->tasks[ids[i]];
        if (watches[i].revents & (POLLIN | POLLHUP | POLLERR))
            ad_read_progress(r, t);
    }
}

static int ad_overlap(uintptr_t a, size_t a_size, uintptr_t b, size_t b_size)
{
    return a <= b ? b - a < a_size : a - b < b_size;
}

#endif

static void ad_execute(ad_run *r, int32_t *const *slots, int nslots)
{
    int i;
    ad_task *root = &r->tasks[0];
#if AD_NO_ALLOC
    if (slots || nslots) {
        ad_fail(r, AD_INVALID, nslots);
        return;
    }
#else
    int32_t *checked_slots[AD_MAX_FDS];
    int checked_fds[AD_MAX_FDS];
    int j;
    /* No caller storage is retained. Validate the entire batch before
     * transferring any descriptor or writing any caller slot.
     */
    if (nslots < 0 || nslots > AD_MAX_FDS ||
        (nslots > 0 && (!slots || (uintptr_t)slots % _Alignof(int32_t *) != 0)) ||
        (nslots == 0 && slots != NULL) ||
        (nslots > 0 && ad_overlap((uintptr_t)slots, (size_t)nslots * sizeof(*slots),
                                  (uintptr_t)r, sizeof(*r)))) {
        ad_fail(r, AD_INVALID, nslots);
        return;
    }
    for (i = 0; i < AD_MAX_FDS; ++i) {
        r->fds[i] = -1;
        r->owners[i] = -1;
    }
    for (i = 0; i < nslots; ++i) {
        int32_t *slot = slots[i];
        int fd, flags, mode, rc;
        struct pollfd watch;
        if (!slot || (uintptr_t)slot % _Alignof(int32_t) != 0 ||
            ad_overlap((uintptr_t)slot, sizeof(*slot), (uintptr_t)r, sizeof(*r)) ||
            ad_overlap((uintptr_t)slot, sizeof(*slot), (uintptr_t)slots,
                       (size_t)nslots * sizeof(*slots))) {
            ad_fail(r, AD_INVALID, i);
            return;
        }
        fd = *slot;
        if (fd < 0) {
            ad_fail(r, AD_INVALID, i);
            return;
        }
        for (j = 0; j < i; ++j) {
            if (ad_overlap((uintptr_t)slot, sizeof(*slot),
                           (uintptr_t)checked_slots[j], sizeof(*slot)) ||
                fd == checked_fds[j]) {
                ad_fail(r, AD_INVALID, i);
                return;
            }
        }
        do {
            flags = fcntl(fd, F_GETFL);
        } while (flags < 0 && errno == EINTR);
        if (flags < 0 || !(flags & O_NONBLOCK)) {
            ad_fail(r, AD_INVALID, flags < 0 ? errno : 0);
            return;
        }
        mode = flags & O_ACCMODE;
        /* O_EVTONLY and O_EXEC can appear as O_RDONLY in F_GETFL even
         * though read cannot consume data from them. */
        if ((mode != O_RDONLY && mode != O_RDWR) || (flags & O_EVTONLY)
#ifdef O_EXEC
            || (flags & O_EXEC)
#endif
        ) {
            ad_fail(r, AD_INVALID, 0);
            return;
        }
        /* A descriptor that cannot be watched must be rejected while the
         * caller still owns the entire batch. Darwin can report POLLNVAL
         * for open devices such as /dev/null; those are not schedulable. */
        do {
            watch.fd = fd;
            watch.events = POLLIN;
            watch.revents = 0;
            rc = poll(&watch, 1, 0);
        } while (rc < 0 && errno == EINTR);
        if (rc < 0) {
            ad_fail(r, AD_IO, errno);
            return;
        }
        if (watch.revents & POLLNVAL) {
            ad_fail(r, AD_INVALID, EBADF);
            return;
        }
        checked_slots[i] = slot;
        checked_fds[i] = fd;
    }
    r->nfds = nslots;
    for (i = 0; i < nslots; ++i) {
        r->fds[i] = checked_fds[i];
        r->owners[i] = 0;
        *checked_slots[i] = -1;
    }
#endif
    r->count = 1;
    root->read_id = -1;
    root->selected = -1;
    root->state = AD_RUNNING;
    ad_wake(r, root);

    while (r->error == AD_OK) {
        uint64_t next = ad_expire(r);
        int live = 0, id;
        if (r->error != AD_OK)
            break;
        for (i = 0; i < r->count; ++i) {
            int state = r->tasks[i].state;
            if (state != AD_DONE && state != AD_STOPPED) {
                live = 1;
                break;
            }
        }
        if (!live) {
            if (root->state == AD_STOPPED)
                ad_fail(r, AD_CANCELLED, 0);
            break;
        }
        /* A cancelled ready task can remain in the ring until it is popped. */
        while (r->ready && r->tasks[r->queue[r->head]].state != AD_READY) {
            r->head = (r->head + 1) % AD_MAX_TASKS;
            --r->ready;
        }
        if (!r->ready && !next) {
            int readers = 0;
            for (i = 0; i < r->count; ++i)
                readers += r->tasks[i].state == AD_READ;
            if (!readers) {
                ad_fail(r, AD_DEADLOCK, 0);
                break;
            }
        }
        ad_poll(r, next);
        if (r->error != AD_OK)
            break;
        /* A blocking poll may return at or beyond a timer's deadline.
         * Publish expired waits before any newly runnable task can send.
         */
        (void)ad_expire(r);
        if (r->error != AD_OK)
            break;
        if (!r->ready)
            continue;
        id = r->queue[r->head];
        r->head = (r->head + 1) % AD_MAX_TASKS;
        --r->ready;
        if (r->tasks[id].state != AD_READY)
            continue;
        r->tasks[id].state = AD_RUNNING;
        ad_step(r, &r->tasks[id]);
        if (r->tasks[id].state == AD_RUNNING)
            ad_wake(r, &r->tasks[id]);
    }
    /* Includes parked, cancelled and completed tasks. Already-released slots
     * are -1, so a descriptor is closed at most once.
     */
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
        if (t->state != AD_DONE)
            t->state = AD_STOPPED;
        t->deadline = 0;
        ad_drop_fd(r, t);
    }
    r->ready = 0;
}
