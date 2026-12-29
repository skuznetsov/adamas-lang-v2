#if AD_REACTOR
/* Level-triggered, per-run subscriptions. The kernel reports a set of
 * directions. Only ad_poll's existing ordered pass can advance a task. */
static void ad_lost_fd(ad_run *r, int id);

#if defined(__linux__)
#if AD_NO_ALLOC
#define AD_EP_EVENT struct ad_ep_event
#define AD_EP_DATA(e) ((e).data)
enum { EPOLL_CTL_ADD = 1, EPOLL_CTL_DEL = 2, EPOLL_CTL_MOD = 3,
       EPOLLIN = 1, EPOLLOUT = 4, EPOLLERR = 8, EPOLLHUP = 16, EPERM = 1 };
#else
#define AD_EP_EVENT struct epoll_event
#define AD_EP_DATA(e) ((e).data.u64)
#define ad_sys_epoll_create() epoll_create1(EPOLL_CLOEXEC)
#define ad_sys_epoll_ctl epoll_ctl
#define ad_sys_epoll_wait epoll_wait
#endif
#elif !AD_NO_ALLOC
#define ad_sys_kqueue kqueue
#define ad_sys_kevent64 kevent64
#endif

static void ad_reactor_close(ad_run *r)
{
    ad_reactor *q = &r->reactor;
    int fd = q->fd;
    if (fd < 0) return;
    q->fd = -1;
    q->reading = q->writing = 0;
    AD_COUNT(reactor_closes, 1);
    int rc = ad_sys_close(fd);
    if (rc < 0) {
        int error = AD_ERROR(rc);
        if (!r->cleanup) r->cleanup = error;
        ad_fail(r, AD_CLOSE, error);
    }
}

static int ad_reactor_open(ad_run *r)
{
    ad_reactor *q = &r->reactor;
    AD_COUNT(reactor_creates, 1);
#if defined(__linux__)
    int fd = ad_sys_epoll_create();
#else
    int fd = ad_sys_kqueue();
#endif
    if (fd < 0) {
        int error = AD_ERROR(fd);
        if (error != EINTR) ad_fail(r, AD_IO, error);
        return 0;
    }
    q->fd = fd;
    /* Never close a newly created queue as a lost user descriptor. */
    for (int i = 0; i < r->nfds; ++i) {
        if (r->fds[i] == fd) {
            ad_lost_fd(r, i);
            return 0;
        }
    }
    return 1;
}

/* One epoll registration is the union of both directions. Each kqueue
 * filter is a separate key. Re-tag every retained filter on a change. */
static int ad_reactor_update(ad_run *r, int id, int old, int want, uint64_t tag)
{
    int fd = r->fds[id], queue = r->reactor.fd;
#if defined(__linux__)
    AD_EP_EVENT event;
    event.events = ((want & 1) ? EPOLLIN : 0) | ((want & 2) ? EPOLLOUT : 0);
    AD_EP_DATA(event) = tag;
    int op = !want ? EPOLL_CTL_DEL : old ? EPOLL_CTL_MOD : EPOLL_CTL_ADD;
    AD_COUNT(reactor_updates, 1);
    return ad_sys_epoll_ctl(queue, op, fd, &event);
#else
    for (int direction = 1; direction <= 2; direction *= 2) {
        if (!((old | want) & direction)) continue;
        struct kevent64_s change;
        change.ident = (uintptr_t)fd;
        change.filter = direction == 1 ? EVFILT_READ : EVFILT_WRITE;
        change.flags = (want & direction) ? EV_ADD | EV_ENABLE : EV_DELETE;
        change.fflags = 0;
        change.data = 0;
        change.udata = tag;
        change.ext[0] = change.ext[1] = 0;
        AD_COUNT(reactor_updates, 1);
        /* No output list means a failed change returns its errno directly. */
        int rc = ad_sys_kevent64(queue, &change, 1, NULL, 0, 0, NULL);
        if (rc < 0) return rc;
    }
    return 0;
#endif
}

/* A failed change can leave a partially modified set. Drop the complete
 * queue before retrying, including on EINTR. A pollable file need not
 * support event filters. Only that capability mismatch selects fallback. */
static int ad_reactor_change(ad_run *r, int id, int want)
{
    ad_reactor *q = &r->reactor;
    uint64_t bit = UINT64_C(1) << id;
    int old = ((q->reading & bit) ? 1 : 0) | ((q->writing & bit) ? 2 : 0);
    if (!old && !want) return 1;
    if (want && q->serial == (UINT64_MAX >> 6)) {
        ad_fail(r, AD_LIMIT, id);
        return -1;
    }
    uint64_t tag = want ? (++q->serial << 6) | (unsigned)id : 0;
    int rc = ad_reactor_update(r, id, old, want, tag);
    if (rc < 0) {
        int error = AD_ERROR(rc);
#if defined(__linux__)
        int unsupported = want && error == EPERM;
#else
        int unsupported = want && error == ENOTSUP;
#endif
        if (error == EBADF) ad_lost_fd(r, id);
        else if (!unsupported && error != EINTR) ad_fail(r, AD_IO, error);
        ad_reactor_close(r);
        if (!unsupported || r->error) return -1;
        q->fd = -2;
        AD_COUNT(reactor_fallbacks, 1);
        return 0;
    }
    if (want & 1) q->reading |= bit;
    else q->reading &= ~bit;
    if (want & 2) q->writing |= bit;
    else q->writing &= ~bit;
    q->tags[id] = tag;
    return 1;
}

/* Retire before close even if the host has another reference to the
 * open file description. No tag contains a recyclable task index. */
static void ad_reactor_forget(ad_run *r, int id)
{
    if ((r->reactor.reading | r->reactor.writing) & (UINT64_C(1) << id))
        (void)ad_reactor_change(r, id, 0);
}

/* -1 returns to the scheduler, 0 uses poll, 1 waits on the queue. */
static int ad_reactor_prepare(ad_run *r, uint64_t reading, uint64_t writing, int immediate)
{
    ad_reactor *q = &r->reactor;
    if (q->fd == -2) return 0;
    if (q->fd < 0 && !ad_reactor_open(r)) return -1;
    uint64_t changed = (q->reading ^ reading) | (q->writing ^ writing);
    /* A nonblocking sample may leave dormant watches in place. The result
     * buffer covers all registrations and only current waiters consume it.
     * Remove every dormant direction before a blocking wait. */
    if (immediate) changed &= reading | writing;
    for (int i = 0; changed && i < r->nfds; ++i) {
        uint64_t bit = UINT64_C(1) << i;
        if (!(changed & bit)) continue;
        int want = ((reading & bit) ? 1 : 0) | ((writing & bit) ? 2 : 0);
        int result = ad_reactor_change(r, i, want);
        if (result <= 0) return result;
        changed &= ~bit;
    }
    return 1;
}

static int ad_reactor_wait(ad_run *r, struct pollfd *watches, const int *ids, int n, int ms)
{
    ad_reactor *q = &r->reactor;
    uint64_t readable = 0, writable = 0;
    AD_COUNT(reactor_waits, 1);
#if defined(__linux__)
    AD_EP_EVENT events[AD_ADMISSION_FDS];
    int capacity = r->nfds;
    int rc = ad_sys_epoll_wait(q->fd, events, capacity, ms);
#else
    struct kevent64_s events[2 * AD_ADMISSION_FDS];
    int capacity = 2 * r->nfds;
    int rc;
    /* A zero budget requests a sample, including an expired timer.
     * Preserve finite and infinite waits when the FIFO is empty. */
    if (ms == 0) {
        rc = ad_sys_kevent64(q->fd, NULL, 0, events, capacity, KEVENT_FLAG_IMMEDIATE, NULL);
    } else {
        struct timespec timeout, *limit = NULL;
        if (ms > 0) {
            timeout.tv_sec = ms / 1000;
            timeout.tv_nsec = (ms % 1000) * 1000000L;
            limit = &timeout;
        }
        rc = ad_sys_kevent64(q->fd, NULL, 0, events, capacity, 0, limit);
    }
#endif
    if (rc <= 0) return rc;
    /* Count batches before filtering, independently of event cardinality. */
    AD_COUNT(nonblocking_signals, ms == 0);
    if (rc > capacity) {
        ad_fail(r, AD_IO, EIO);
        return 0;
    }
    AD_COUNT(reactor_events, rc);
    /* A retained registration can be ready without a current waiter.
     * Only a completely decoded batch may certify an empty active set. */
    int decoded = 0, active = 0;
#if !defined(__linux__)
    int error = 0, first = n;
#endif
    for (int i = 0; i < rc; ++i) {
#if defined(__linux__)
        uint64_t tag = AD_EP_DATA(events[i]);
#else
        uint64_t tag = events[i].udata;
#endif
        int id = (int)(tag & 63);
        if (id >= r->nfds) continue;
        uint64_t bit = UINT64_C(1) << id;
        if (!((q->reading | q->writing) & bit) || q->tags[id] != tag) continue;
#if defined(__linux__)
        uint32_t flags = events[i].events;
        if (flags & (EPOLLIN | EPOLLOUT | EPOLLHUP | EPOLLERR)) ++decoded;
        if (flags & (EPOLLIN | EPOLLHUP | EPOLLERR)) readable |= bit;
        if (flags & (EPOLLOUT | EPOLLHUP | EPOLLERR)) writable |= bit;
#else
        if (events[i].ident != (uintptr_t)r->fds[id]) continue;
        short direction = events[i].filter == EVFILT_READ ? POLLIN :
                          events[i].filter == EVFILT_WRITE ? POLLOUT : 0;
        if (!direction || (events[i].flags & EV_ERROR)) {
            int detail = direction && events[i].data ? (int)events[i].data : EIO;
            if (detail == EBADF) {
                ad_lost_fd(r, id);
                continue;
            }
            /* Preserve the first active task/arm error even if the kernel
             * returns errors in reverse. Retire all lost numbers first. */
            for (int j = 0; j < first; ++j) {
                if (ids[j] == id && (!direction || watches[j].events == direction)) {
                    first = j;
                    error = detail;
                    break;
                }
            }
            continue;
        }
        /* EV_EOF can coexist with buffered data. Attempt the transfer. */
        if ((direction == POLLIN ? q->reading : q->writing) & bit) ++decoded;
        if (direction == POLLIN) readable |= bit;
        else writable |= bit;
#endif
    }
#if !defined(__linux__)
    if (error) ad_fail(r, AD_IO, error);
#endif
    if (r->error) return 0;
#if defined(__linux__) && defined(__aarch64__) && defined(__clang__) && AD_NO_ALLOC
    /* Keep this short scatter loop inside the audited ELF instruction set.
     * Vectorizing it also reads interleaved poll fields that are not needed. */
#pragma clang loop vectorize(disable) interleave(disable)
#endif
    for (int i = 0; i < n; ++i) {
        uint64_t ready = watches[i].events == POLLIN ? readable : writable;
        if (ready & (UINT64_C(1) << ids[i])) {
            watches[i].revents = watches[i].events;
            active = 1;
        }
    }
    AD_COUNT(nonblocking_dormant, ms == 0 && decoded == rc && !active);
    return decoded == rc && !active ? 0 : rc;
}
#endif
