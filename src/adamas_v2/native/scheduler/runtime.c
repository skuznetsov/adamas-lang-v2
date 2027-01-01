/* Cooperative scheduler. The generated translation unit supplies ad_step.
 * A run owns its queues, task slots and descriptors. Only closed scopes recycle.
 */

/* The closed execution path must stay independent of compiler-emitted
 * libc helpers, including at -O0. */
_Static_assert(sizeof(ad_run) <= 65536, "scheduler run exceeds the stack storage budget");
_Static_assert(AD_MAX_TASKS >= 1 && AD_MAX_TASKS <= 64 && AD_MAX_SCOPES >= 1 && AD_MAX_SCOPES <= 64 &&
               AD_MAX_CHANNELS >= 1 && AD_MAX_CHANNELS <= 64 && AD_MAX_FDS >= 1 && AD_MAX_FDS <= 64 &&
               AD_LOCALS >= 1 && AD_LOCALS <= 64 && AD_POOL_WORDS >= 1 && AD_POOL_WORDS <= 4096,
               "invalid scheduler storage bounds");
/* Admission still checks the free gap between FIFO and task storage.
 * Individual byte views cannot exceed even an otherwise empty pool. */
enum { AD_POOL_BYTES = AD_POOL_WORDS * sizeof(int32_t) };

static void ad_zero(void *data, size_t bytes)
{
#if AD_NO_ALLOC
    volatile unsigned char *p = data;
    while (bytes--) *p++ = 0;
#else
    memset(data, 0, bytes);
#endif
}

#if AD_HAS_OWNED_BUFFER
/* Keep the active descriptor in the existing I/O fields, including
 * across a parked operation. The active entry in owned_saved is empty.
 * Reading another slot never changes the order of destruction. */
static int ad_owned_select(ad_task *t, int slot)
{
    if (slot < 0 || slot >= AD_OWNER_SLOTS) return 0;
#if AD_OWNER_SLOTS > 1
    if (slot == t->owned_active_slot) return 1;
    if (t->read_capacity && !t->owned_buffer) return 0; /* pool reservation */
    t->owned_saved[t->owned_active_slot] = (ad_owned_saved){
        t->owned_buffer, t->read_capacity, t->read_count, t->read_limit
    };
    ad_owned_saved *next = &t->owned_saved[slot];
    t->owned_buffer = next->buffer;
    t->read_capacity = next->read_capacity;
    t->read_count = next->read_count;
    t->read_limit = next->read_limit;
    *next = (ad_owned_saved){0};
    t->owned_active_slot = (uint8_t)slot;
#else
    (void)t;
#endif
    return 1;
}

#if AD_OWNER_SLOTS > 1
static int ad_owned_order_remove(ad_task *t, int slot)
{
    for (int i = 0; i < t->owned_order_count; ++i) {
        if (t->owned_order[i] != slot) continue;
        --t->owned_order_count;
        for (; i < t->owned_order_count; ++i)
            t->owned_order[i] = t->owned_order[i + 1];
        return 1;
    }
    return 0;
}

/* A local move rebinds a registered obligation. Only allocation and
 * successful transfer to a child may introduce a new one. */
static void ad_owned_touch(ad_task *t, int slot)
{
    if (ad_owned_order_remove(t, slot))
        t->owned_order[t->owned_order_count++] = (uint8_t)slot;
}
#endif

static int ad_owned_any(const ad_task *t)
{
#if AD_OWNER_SLOTS > 1
    return t->owned_order_count != 0;
#else
    return t->owned_buffer != NULL;
#endif
}
#endif

/* Publish initialized prefixes rather than clearing all task slots
 * and the pool. The wrapper writes plan/metrics before admission. The
 * root needs all its locals even when it takes no arguments, since spawn
 * copies the entire local array. */
static void ad_init(ad_run *r)
{
    ad_zero(&r->tasks[0], sizeof(r->tasks[0]));
    r->head = r->ready = r->count = r->nchan = r->nfds = r->pool_used = 0;
    r->error = r->detail = r->cleanup = 0;
    r->ticket = 0;
#if AD_HAS_SCOPE
    r->norder = 0;
#if AD_PRIVATE_AWAIT
    ad_zero(r->held, sizeof(r->held));
#if AD_HAS_COMPLETIONS
    ad_zero(r->pending, sizeof(r->pending));
#endif
#endif
#endif
#if AD_HAS_READ_BUFFER
    r->read_words = 0;
#endif
#if AD_HAS_WATCHES
    r->io_waiters = 0;
#endif
#if AD_REACTOR
    r->reactor.fd = -1;
    r->reactor.reading = r->reactor.writing = r->reactor.serial = 0;
#endif
#if AD_REPLAY
    r->eof = 0;
#endif
#if AD_NO_ALLOC && AD_HAS_TIMER && !defined(__linux__)
    r->timebase[0] = r->timebase[1] = 0;
#endif
}

#if AD_PROFILE
/* No timers, callbacks, globals or event log. Storage belongs to the
 * caller and is cleared once after output/descriptor alias checks. */
static void ad_profile_add(ad_run *r, uint64_t *counter, uint64_t amount)
{
    if (amount > UINT64_MAX - *counter) {
        *counter = UINT64_MAX;
        r->metrics->saturated = 1;
    } else {
        *counter += amount;
    }
}
#define AD_COUNT(field, amount) ad_profile_add(r, &r->metrics->field, (uint64_t)(amount))

static void ad_profile_dispatch(ad_run *r, ad_task *t)
{
    AD_COUNT(dispatches, 1);
    AD_COUNT(root_dispatches, t == r->tasks);
    if ((unsigned)t->pc < AD_SITES) AD_COUNT(site_hits[t->pc], 1);
}
#else
#define AD_COUNT(field, amount)
#define ad_profile_dispatch(r, t)
#endif

static void ad_fail(ad_run *r, int error, int detail)
{
    if (r->error == AD_OK) {
        r->error = error;
        r->detail = detail;
    }
}

#include "reactor.c"

/* Channel waits and task completions are disjoint. The same monotonic
 * sequence orders both, including successes before race registration. */
static int ad_issue_ticket(ad_run *r, ad_task *t)
{
    if (r->ticket == UINT64_MAX) {
        ad_fail(r, AD_LIMIT, 0);
        return 0;
    }
    t->ticket = ++r->ticket;
    return 1;
}

static int ad_local(int dst)
{
    return dst >= 0 && dst < AD_LOCALS;
}

#if AD_HAS_WATCHES
/* One bit per task, even when a listener watches several directions.
 * Only a wake or teardown can retire a registration. A partial transfer
 * or a retry keeps its bit across dispatches. */
static void ad_watch_io(ad_run *r, ad_task *t)
{
    r->io_waiters |= UINT64_C(1) << (t - r->tasks);
}
#endif

static void ad_wake(ad_run *r, ad_task *t)
{
    if (t->state == AD_READY || t->state == AD_DONE || t->state == AD_STOPPED)
        return;
    if (r->ready >= AD_MAX_TASKS) {
        ad_fail(r, AD_LIMIT, 0);
        return;
    }
#if AD_HAS_WATCHES
    if (r->io_waiters)
        r->io_waiters &= ~(UINT64_C(1) << (t - r->tasks));
#endif
    t->state = AD_READY;
    t->deadline = 0;
    r->queue[(r->head + r->ready) % AD_MAX_TASKS] = (int)(t - r->tasks);
    ++r->ready;
    AD_COUNT(enqueues, 1);
#if AD_PROFILE
    if ((uint64_t)r->ready > r->metrics->peak_ready)
        r->metrics->peak_ready = (uint64_t)r->ready;
#endif
}

#if AD_LOCAL_STEPS
#if AD_REPLAY || AD_HAS_TIMER || AD_HAS_MUX
#error "local turns cannot skip a trace, clock or listener arbitration"
#endif
/* A local instruction cannot change the watch set or ready ring. A
 * running task guarantees liveness, and pop left space for its wake.
 * In the solo case the ring is empty before and after the turn. */
static int ad_local_allowed(ad_run *r)
{
#if AD_HAS_WATCHES
    return !r->io_waiters;
#else
    return 1;
#endif
}

static ad_task *ad_local_next(ad_run *r, ad_task *t)
{
    if (r->error || !ad_local_allowed(r))
        return NULL;
    if (!r->ready)
        return t;
    ad_task *next = &r->tasks[r->queue[r->head]];
    /* Let the outer loop drain cancelled entries and handle limits. */
    if (next->state != AD_READY || r->ready >= AD_MAX_TASKS)
        return NULL;
    /* Append this task, then pop the old head. The length is unchanged.
     * Both tasks have zero deadlines and neither has a pending watch. */
    r->queue[(r->head + r->ready) % AD_MAX_TASKS] = (int)(t - r->tasks);
    r->head = (r->head + 1) % AD_MAX_TASKS;
    t->state = AD_READY;
    next->state = AD_RUNNING;
    return next;
}

/* Peak occupancy was already observed just before the preceding pop. */
#define AD_FUSED() do { AD_COUNT(enqueues, 1); AD_COUNT(fused_steps, 1); ad_profile_dispatch(r, t); } while (0)
#endif

#if AD_HAS_TIMER
static uint64_t ad_now(ad_run *r)
{
#if AD_REPLAY
    /* Zero denotes no deadline. At most MAX_STEPS waits of INT32_MAX ms. */
    uint64_t now = 1 + r->plan->elapsed_ms * UINT64_C(1000000);
#elif defined(__linux__) && AD_NO_ALLOC
    struct timespec ts;
    int rc = ad_sys_clock(&ts);
    uint64_t now = 0;
    if (rc < 0) {
        ad_fail(r, AD_CLOCK, AD_ERROR(rc));
    } else if (ts.tv_sec < 0 || ts.tv_nsec < 0 || ts.tv_nsec >= 1000000000L ||
               (uint64_t)ts.tv_sec > (UINT64_MAX - (uint64_t)ts.tv_nsec) / UINT64_C(1000000000)) {
        ad_fail(r, AD_CLOCK, EIO);
    } else {
        now = (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
        if (!now) ad_fail(r, AD_CLOCK, EIO);
    }
#elif AD_NO_ALLOC
    if (!r->timebase[0] && ad_sys_timebase(r->timebase) != 0) {
        ad_fail(r, AD_CLOCK, EIO);
        return 0;
    }
    uint64_t now = ad_nanoseconds(ad_sys_ticks(), r->timebase[0], r->timebase[1]);
    if (!now)
        ad_fail(r, AD_CLOCK, EIO);
#else
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (now == 0)
        ad_fail(r, AD_CLOCK, errno);
#endif
    return now;
}
#endif

static int ad_deadline(ad_run *r, ad_task *t, int32_t ms)
{
    if (ms < -1) {
        ad_fail(r, AD_INVALID, 0);
        return 0;
    }
    if (ms == -1) {
        t->deadline = 0;
        return 1;
    }
#if AD_HAS_TIMER
    {
        uint64_t now = ad_now(r), delta;
        if (r->error != AD_OK)
            return 0;
        delta = (uint64_t)ms * UINT64_C(1000000);
        t->deadline = UINT64_MAX - now < delta ? UINT64_MAX : now + delta;
        return 1;
    }
#else
    /* A zero-duration wait is resolved before parking. */
    ad_fail(r, AD_INVALID, 0);
    return 0;
#endif
}

#if AD_HAS_READ_BUFFER
/* FIFOs grow from the low end. One private byte buffer per task grows
 * the high end downward. No pointer into the pool survives a dispatch. */
static void ad_buffer_init(ad_run *r, ad_task *t, int capacity)
{
    int words;
#if AD_HAS_OWNED_BUFFER
    if (ad_owned_any(t)) {
        ad_fail(r, AD_INVALID, capacity);
        return;
    }
#endif
    if (capacity < 1 || capacity > AD_POOL_BYTES) {
        ad_fail(r, AD_INVALID, capacity);
        return;
    }
    t->read_count = 0;
    t->read_limit = 0;
    /* Re-entering the same declaration invalidates the prior prefix. */
    if (t->read_capacity == capacity) return;
    words = (capacity + 3) / 4;
    if (t->read_capacity || words > AD_POOL_WORDS - r->pool_used - r->read_words) {
        ad_fail(r, AD_LIMIT, words);
        return;
    }
    /* Release can move the entire reservation, including a short
     * read's unused tail and the padding of the last word. */
    t->read_base = AD_POOL_WORDS - r->read_words - words;
    ad_zero(&r->pool[t->read_base], (size_t)words * sizeof(r->pool[0]));
    r->read_words += words;
    t->read_capacity = capacity;
}
#endif

#if AD_HAS_READ_BUFFER || AD_HAS_OWNED_BUFFER
static void ad_buffer_release(ad_run *r, ad_task *t)
{
#if AD_HAS_OWNED_BUFFER
    uint8_t *owned = t->owned_buffer;
    /* Clear ownership before free so every teardown path is idempotent. */
    t->owned_buffer = NULL;
    if (owned) {
        t->read_capacity = t->read_count = t->read_limit = 0;
#if AD_OWNER_SLOTS > 1
        ad_owned_order_remove(t, t->owned_active_slot);
#endif
    }
    if (owned) free(owned);
#endif
#if AD_HAS_READ_BUFFER
    int start, words, i;
    if (!t->read_capacity) return;
    start = AD_POOL_WORDS - r->read_words;
    words = (t->read_capacity + 3) / 4;
    /* Move younger buffers up, including those of parked readers and writers. */
    if (start < t->read_base) {
        ad_copy(&r->pool[start + words], &r->pool[start], t->read_base - start);
        for (i = 0; i < r->count; ++i) {
            ad_task *other = &r->tasks[i];
            if (other->read_capacity
#if AD_HAS_OWNED_BUFFER
                && !other->owned_buffer
#endif
                && other->read_base < t->read_base)
                other->read_base += words;
        }
    }
    r->read_words -= words;
    t->read_capacity = t->read_count = t->read_limit = 0;
#else
    (void)r;
#endif
}

#if AD_HAS_OWNED_BUFFER
static void ad_owned_drop(ad_run *r, ad_task *t, int slot)
{
    if (!ad_owned_select(t, slot)) {
        ad_fail(r, AD_INVALID, slot);
        return;
    }
    if (t->owned_buffer)
        ad_buffer_release(r, t);
}

#if AD_OWNER_SLOTS > 1
/* Change the slot of one live descriptor, without moving bytes or
 * yielding between removal and registration. Both directions use this:
 * extracting a still-live local and installing a replacement by move. */
static void ad_owned_rehome(ad_run *r, ad_task *t, int src, int dst)
{
    if (src == dst || !ad_owned_select(t, dst) || t->owned_buffer || t->read_capacity ||
        !ad_owned_select(t, src) || !t->owned_buffer || !ad_owned_order_remove(t, src)) {
        ad_fail(r, AD_INVALID, src);
        return;
    }
    /* Selection loaded src and saved the empty dst. Keep the descriptor
     * active under its new identity. The saved entry for src is empty. */
    t->owned_active_slot = (uint8_t)dst;
    t->owned_order[t->owned_order_count++] = (uint8_t)dst;
}

/* Registration order is path-dependent after a field refill. Release
 * only the leaving subset, newest first, without touching other slots. */
static void ad_owned_drop_mask(ad_run *r, ad_task *t, uint64_t mask)
{
    for (int i = t->owned_order_count; i > 0; --i) {
        int slot = t->owned_order[i - 1];
        if (mask & (UINT64_C(1) << slot))
            ad_owned_drop(r, t, slot);
    }
}
#endif

static void ad_owned_release_all(ad_run *r, ad_task *t)
{
#if AD_OWNER_SLOTS > 1
    while (t->owned_order_count) {
        int slot = t->owned_order[t->owned_order_count - 1];
        if (!ad_owned_select(t, slot)) {
            ad_fail(r, AD_INVALID, slot);
            return;
        }
        if (t->owned_buffer) {
            ad_buffer_release(r, t);
        } else {
            ad_owned_order_remove(t, slot);
        }
    }
#endif
    /* This also releases a pooled read reservation when there are no owners. */
    ad_buffer_release(r, t);
}
#endif
#endif

#if AD_HAS_READ_BUFFER
/* A private turn passes a compiler-allocated word or its loop local.
 * Check the current prefix before touching the byte or the destination.
 * The destination address never escapes this turn. */
static inline __attribute__((always_inline)) void ad_buffer_load(ad_run *r, ad_task *t, int index, int32_t *dst)
{
    if ((unsigned)index >= (unsigned)t->read_count) {
        ad_fail(r, AD_INVALID, index);
        return;
    }
#if AD_HAS_OWNED_BUFFER
    if (t->owned_buffer) {
        if (index >= t->read_capacity) {
            ad_fail(r, AD_INVALID, index);
            return;
        }
        *dst = t->owned_buffer[index];
        return;
    }
#endif
#if AD_BORROWED_INPUT
    *dst = r->input[index];
#else
    *dst = ((unsigned char *)&r->pool)[4 * t->read_base + index];
#endif
}

/* A view has no address or task ID. The compiler ties its two words
 * to this task and excludes refills during the loan. Validate the
 * parent against the live prefix before doing any offset arithmetic. */
#if defined(__linux__) && defined(__x86_64__) && AD_NO_ALLOC && defined(__clang__)
/* LLVM 22 can check the caller's guard before a proposed tail call,
 * then lower the stacked arguments as a normal call. Keep the guard
 * after the call so the ELF proof covers the entire return path. */
__attribute__((not_tail_called))
#endif
static void ad_slice_make(ad_run *r, ad_task *t, int base, int size,
                          int offset, int count, int suffix, int dst)
{
    if (!ad_local(dst) || dst >= AD_LOCALS - 1 || base < 0 || base > t->read_count ||
        size < 0 || size > t->read_count - base || offset < 0 || offset > size) {
        ad_fail(r, AD_INVALID, offset);
        return;
    }
    if (suffix) count = size - offset;
    if (count < 0 || count > size - offset) {
        ad_fail(r, AD_INVALID, count);
        return;
    }
    t->v[dst] = base + offset;
    t->v[dst + 1] = count;
}

/* Resolve the view for this turn only. Validate against the initialized
 * prefix before adding offsets, including null plus zero at the C ABI. */
static inline const uint8_t *ad_slice_data(ad_run *r, ad_task *t, int base, int size)
{
    if (base < 0 || base > t->read_count || size < 0 || size > t->read_count - base) {
        ad_fail(r, AD_INVALID, base);
        return NULL;
    }
#if AD_BORROWED_INPUT
    const uint8_t *p = r->input;
#else
    if (t->read_count > t->read_capacity) {
        ad_fail(r, AD_INVALID, size);
        return NULL;
    }
    const uint8_t *p;
#if AD_HAS_OWNED_BUFFER
    if (t->owned_buffer) p = t->owned_buffer;
    else
#endif
    {
        if (t->read_capacity > AD_POOL_BYTES || t->read_base < AD_POOL_WORDS - r->read_words ||
            t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4) {
            ad_fail(r, AD_INVALID, t->read_base);
            return NULL;
        }
        p = (const uint8_t *)&r->pool + 4 * t->read_base;
    }
#endif
    return size ? p + base : NULL;
}

/* Only the remaining extent survives the turn. A negative length marks
 * exhaustion without forming end + 1 at INT32_MAX. A zero length is a
 * real final field for split, but never a phantom line after LF. */
static int ad_slice_next(ad_run *r, ad_task *t, int cursor, int dst, int separator)
{
    if (!ad_local(cursor) || cursor >= AD_LOCALS - 1 || !ad_local(dst) || dst >= AD_LOCALS - 1 ||
        separator < -1 || separator > 255) {
        ad_fail(r, AD_INVALID, cursor);
        return 0;
    }
    int base = t->v[cursor], size = t->v[cursor + 1];
    int lines = separator == -1;
    if (size == -1 || (lines && !size)) return 0;
    const uint8_t *p = ad_slice_data(r, t, base, size);
    if (r->error != AD_OK) return 0;
    int stop = lines ? 10 : separator;
    int n = 0;
    while (n < size && p[n] != stop) ++n;
    t->v[dst] = base;
    t->v[dst + 1] = n - (lines && n < size && n > 0 && p[n - 1] == 13);
    if (n == size) {
        t->v[cursor + 1] = -1;
    } else {
        t->v[cursor] += n + 1;
        t->v[cursor + 1] -= n + 1;
    }
    return 1;
}

static void ad_slice_get(ad_run *r, ad_task *t, int base, int size, int index, int dst)
{
    if (!ad_local(dst) || base < 0 || base > t->read_count ||
        size < 0 || size > t->read_count - base || (unsigned)index >= (unsigned)size) {
        ad_fail(r, AD_INVALID, index);
        return;
    }
    ad_buffer_load(r, t, base + index, &t->v[dst]);
}

static void ad_buffer_get(ad_run *r, ad_task *t, int index, int dst)
{
    if (!ad_local(dst)) {
        ad_fail(r, AD_INVALID, index);
        return;
    }
    ad_buffer_load(r, t, index, &t->v[dst]);
}
#endif

#if AD_HAS_OWNED_BUFFER
/* 0 is success, 1 is an invalid size, 2 is allocation failure, and 3 is busy. */
static int ad_owned_allocate(ad_task *t, int capacity)
{
    uint8_t *buffer;
    if (capacity < 1) return 1;
    if (t->owned_buffer || t->read_capacity) return 3;
#if AD_OWNER_SLOTS > 1
    if (t->owned_order_count >= AD_OWNER_SLOTS) return 3;
#endif
    buffer = malloc((size_t)capacity);
    if (!buffer) return 2;
    t->owned_buffer = buffer;
    t->read_capacity = capacity;
    t->read_count = t->read_limit = 0;
#if AD_OWNER_SLOTS > 1
    t->owned_order[t->owned_order_count++] = t->owned_active_slot;
#endif
    return 0;
}

static void ad_owned_new(ad_run *r, ad_task *t, int capacity, int dst)
{
    int allocation;
    int32_t *out;
    if (!ad_local(dst) || dst > AD_LOCALS - 3) {
        ad_fail(r, AD_INVALID, dst);
        return;
    }
    out = &t->v[dst];
    allocation = ad_owned_allocate(t, capacity);
    if (allocation == 3) {
        ad_fail(r, AD_INVALID, capacity);
        return;
    }
    if (allocation) {
        out[0] = 1;
        out[1] = allocation == 1 ? 0 : 1;
        out[2] = capacity;
        return;
    }
    out[0] = out[1] = out[2] = 0;
}

/* ad_spawn has admitted a fresh, zeroed child. Validate the entire
 * mapping before moving any pointer. Selecting a slot only changes
 * which descriptor is active, never who owns it or its drop order. */
static void ad_owned_transfer(ad_run *r, ad_task *parent, int child_id,
                              const uint8_t *sources, int count)
{
    if (child_id < 0 || child_id >= r->count || count < 1 || count > AD_OWNER_SLOTS) {
        ad_fail(r, AD_INVALID, child_id);
        return;
    }
    ad_task *child = &r->tasks[child_id];
    if (child == parent || ad_owned_any(child) || child->read_capacity) {
        ad_fail(r, AD_INVALID, child_id);
        return;
    }
#if AD_OWNER_SLOTS > 1
    uint64_t live = 0;
    for (int i = 0; i < parent->owned_order_count; ++i)
        live |= UINT64_C(1) << parent->owned_order[i];
#else
    uint64_t live = 1;
#endif
    for (int i = 0; i < count; ++i) {
        int src = sources[i];
        if (src >= AD_OWNER_SLOTS || !(live & (UINT64_C(1) << src)) ||
            !ad_owned_select(parent, src) || !parent->owned_buffer ||
            parent->read_capacity < 1 || parent->read_count < 0 ||
            parent->read_count > parent->read_capacity) {
            ad_fail(r, AD_INVALID, src);
            return;
        }
        live &= ~(UINT64_C(1) << src);
    }
    /* No dispatch or fallible operation between preflight and commit.
     * Child slots are contiguous in the formal's flattened field order. */
    for (int dst = 0; dst < count; ++dst) {
        int src = sources[dst];
        ad_owned_select(parent, src);
        ad_owned_select(child, dst);
        child->owned_buffer = parent->owned_buffer;
        child->read_capacity = parent->read_capacity;
        child->read_count = parent->read_count;
        child->read_limit = 0;
        parent->owned_buffer = NULL;
        parent->read_capacity = parent->read_count = parent->read_limit = 0;
#if AD_OWNER_SLOTS > 1
        ad_owned_order_remove(parent, src);
        child->owned_order[child->owned_order_count++] = (uint8_t)dst;
#endif
    }
}
#endif

#if AD_HAS_BUFFER_PAIRS
/* Check the whole replacement before writing a byte. The generated stores
 * and prefix publication share one turn. No pointer survives a yield. */
static volatile uint8_t *ad_buffer_begin(ad_run *r, ad_task *t, int size, int owned, int dst)
{
    int32_t *out;
    if (!ad_local(dst) || dst > AD_LOCALS - 3 || size < 0) {
        ad_fail(r, AD_INVALID, dst);
        return NULL;
    }
    out = &t->v[dst];
#if AD_HAS_OWNED_BUFFER
    if (owned) {
        ad_owned_new(r, t, size ? size : 1, dst);
        if (r->error || out[0]) return NULL;
        return t->owned_buffer;
    }
#endif
    if (owned || t->read_capacity < 1) {
        ad_fail(r, AD_INVALID, size);
        return NULL;
    }
    t->read_count = t->read_limit = 0;
    if (size > t->read_capacity) {
        out[0] = 1;
        out[1] = 0; /* BufferError::TooSmall */
        out[2] = size;
        return NULL;
    }
    out[0] = out[2] = 0;
    out[1] = size;
#if AD_HAS_OWNED_BUFFER
    if (t->owned_buffer) return t->owned_buffer;
#endif
    if (t->read_capacity > AD_POOL_BYTES || t->read_base < AD_POOL_WORDS - r->read_words ||
        t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4) {
        ad_fail(r, AD_INVALID, t->read_base);
        return NULL;
    }
    return (uint8_t *)&r->pool + 4 * t->read_base;
}

/* A signed input is sign-extended to 64 bits before conversion to unsigned.
 * Subtraction is modulo 2^64, including for the most negative Int64.
 * Count first, then fill backwards in the checked destination. */
static void ad_decimal(ad_run *r, ad_task *t, uint64_t bits, int is_signed, int owned, int dst)
{
    int negative = is_signed && (bits >> 63);
    uint64_t magnitude = negative ? UINT64_C(0) - bits : bits;
    int size = negative + 1;
    for (uint64_t n = magnitude; n >= 10; n /= 10) ++size;
    volatile uint8_t *p = ad_buffer_begin(r, t, size, owned, dst);
    if (!p) return;
    int i = size;
    do {
        p[--i] = (uint8_t)('0' + magnitude % 10);
        magnitude /= 10;
    } while (magnitude);
    if (negative) p[0] = '-';
    t->read_count = size;
}
#endif

/* Release task storage even in a unit without descriptors. Remove ownership
 * before close. A failed close must never be retried since the descriptor
 * number may already have been reused by the operating system. */
static void ad_drop_fd(ad_run *r, ad_task *t)
{
#if AD_HAS_OWNED_BUFFER
    ad_owned_release_all(r, t);
#elif AD_HAS_READ_BUFFER
    ad_buffer_release(r, t);
#endif
#if AD_HAS_IO
    int i, id = (int)(t - r->tasks);
#if AD_HAS_WATCHES
    /* Cancellation can stop a parked task without waking it. */
    r->io_waiters &= ~(UINT64_C(1) << id);
#endif
    t->io_id = -1;
    for (i = 0; i < r->nfds; ++i) {
        int fd;
        if (r->owners[i] != id)
            continue;
#if AD_REACTOR
        ad_reactor_forget(r, i);
#endif
        fd = r->fds[i];
        r->owners[i] = -1;
        r->fds[i] = -1;
#if AD_REPLAY
        if (fd >= 0) r->plan->closed |= UINT64_C(1) << i;
#else
        AD_COUNT(closes, fd >= 0);
        int rc = fd >= 0 ? ad_sys_close(fd) : 0;
        if (rc < 0) {
            int e = AD_ERROR(rc);
            if (!r->cleanup)
                r->cleanup = e;
            ad_fail(r, AD_CLOSE, e);
        }
#endif
    }
#else
    (void)r; (void)t;
#endif
}

#if AD_PRIVATE_AWAIT
#if !AD_NO_ALLOC || !AD_HAS_SCOPE || AD_REPLAY || AD_HAS_IO || AD_HAS_TIMER || AD_HAS_MUX
#error "Private awaits require an untimed scoped native scheduler"
#endif
/* Both paths must choose the same lowest ID. A held ID stays AD_FREE
 * so no scan can mistake a recycled frame for a live or failed child. */
static int ad_available_id(ad_run *r)
{
    int id;
    for (id = 1; id < r->count; ++id)
        if (!r->held[id] && r->tasks[id].state == AD_FREE) break;
    return id;
}

/* Cleanup visits even inert records. A new ID needs defined metadata.
 * A reused ID has already released its resources and keeps its payload. */
static int ad_reserve_await(ad_run *r)
{
    int id = ad_available_id(r);
    if (id >= AD_MAX_TASKS) {
        ad_fail(r, AD_LIMIT, 0);
        return -1;
    }
    if (id == r->count) {
        ad_zero(&r->tasks[id], sizeof(r->tasks[id]));
        r->tasks[id].state = AD_FREE;
        ++r->count;
    }
    return id;
}

static void ad_hold_await(ad_run *r, ad_task *t)
{
    int id = ad_reserve_await(r);
    if (id < 0) return;
    r->held[id] = (uint8_t)t->active;
#if AD_HAS_COMPLETIONS
    ++r->pending[t - r->tasks];
#endif
}

static void ad_finish_await(ad_run *r, ad_task *t)
{
#if AD_HAS_COMPLETIONS
    --r->pending[t - r->tasks];
#endif
#if AD_HAS_RACE || AD_HAS_COMPLETIONS
    /* No handle can observe this ticket, but exhaustion is observable. */
    if (r->ticket == UINT64_MAX) ad_fail(r, AD_LIMIT, 0);
    else ++r->ticket;
#endif
    (void)r;
    (void)t;
}

#if AD_HAS_FAILURE
/* Only the immediate await knows this ID. Keep an inert terminal record
 * in creation order for scope release, without enqueuing a child, copying
 * the frame or parking a joiner. Until observation its ID occupies the
 * outcome tag word. A cancelled computation leaves no failure behind
 * unless it already executed ad_fail_await. */
static void ad_hold_typed_await(ad_run *r, ad_task *t, int dst)
{
    int id = ad_reserve_await(r);
    if (id < 0) return;
    ad_task *record = &r->tasks[id];
    record->state = AD_DONE;
    record->parent = (int)(t - r->tasks);
    record->group = t->active;
    record->failure_width = record->observed = 0;
    r->order[r->norder++] = id;
    t->v[dst] = id;
#if AD_HAS_COMPLETIONS
    ++r->pending[t - r->tasks];
#endif
}

static void ad_fail_await(ad_run *r, ad_task *t, int id, const int32_t *payload, int width)
{
    ad_finish_await(r, t);
    if (r->error) return;
    ad_task *record = &r->tasks[id];
    ad_copy(record->message, payload, width);
    record->failure_width = width;
}
#endif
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
    for (i = 0; i < 64; ++i) {
        if ((move_mask & (UINT64_C(1) << i)) &&
            (i >= r->nfds || r->owners[i] != owner || r->fds[i] < 0)) {
            ad_fail(r, AD_INVALID, i);
            return;
        }
    }
#if AD_REACTOR
    /* A moved descriptor must not carry its former owner's registration. */
    if (move_mask & (r->reactor.reading | r->reactor.writing)) {
        for (i = 0; i < r->nfds; ++i)
            if (move_mask & (UINT64_C(1) << i)) ad_reactor_forget(r, i);
        if (r->error) return;
    }
#endif
    id = r->count;
#if AD_PRIVATE_AWAIT
    id = ad_available_id(r);
#elif AD_HAS_SCOPE
    for (id = 1; id < r->count && r->tasks[id].state != AD_FREE; ++id) {}
#endif
    if (id >= AD_MAX_TASKS) {
        ad_fail(r, AD_LIMIT, 0);
        return;
    }
    child = &r->tasks[id];
    /* Fresh and recycled slots have the same initialization contract.
     * The parent supplies every local. Clear only the rest of the task. */
    _Static_assert(__builtin_offsetof(ad_task, v) == 0, "task locals must be first");
    ad_copy(child->v, t->v, AD_LOCALS);
    ad_zero((unsigned char *)child + sizeof(child->v), sizeof(*child) - sizeof(child->v));
    if (id == r->count) ++r->count;
#if AD_HAS_SCOPE
    child->parent = owner;
    child->group = child->active = t->active;
    if (child->group) ++r->scopes[child->group].live;
    r->order[r->norder++] = id;
#endif
    child->pc = pc;
    child->io_id = -1;
    child->selected = -1;
    for (i = 0; i < r->nfds; ++i)
        if (move_mask & (UINT64_C(1) << i))
            r->owners[i] = id;
    child->state = AD_RUNNING;
    t->v[dst] = id;
    AD_COUNT(spawned, 1);
    ad_wake(r, child);
}

#if AD_HAS_FAILURE
/* Do not erase an unhandled worker failure at scope or invocation exit. */
static void ad_check_observed(ad_run *r, int id)
{
    ad_task *task = &r->tasks[id];
    if (task->state == AD_DONE && task->failure_width && !task->observed)
        ad_fail(r, AD_INVALID, id);
}
#endif

#if AD_HAS_SCOPE
/* A task inherits its birth group, then pushes only the scopes it owns.
 * A member cannot finish with an open inner scope. The final member wakes
 * a draining owner to retry the leave step, never to run past it. */
static void ad_scope_enter(ad_run *r, ad_task *t)
{
    int group;
    for (group = 1; group <= AD_MAX_SCOPES; ++group) {
        if (r->scopes[group].owner < 0) {
            r->scopes[group].owner = (int)(t - r->tasks);
            r->scopes[group].previous = t->active;
            r->scopes[group].live = 0;
            t->active = group;
            return;
        }
    }
    ad_fail(r, AD_LIMIT, 0);
}

static void ad_member_done(ad_run *r, ad_task *t)
{
    int group = t->group;
    if (group && --r->scopes[group].live == 0) {
        ad_task *owner = &r->tasks[r->scopes[group].owner];
        if (owner->state == AD_DRAIN && owner->active == group)
            ad_wake(r, owner);
    }
}

/* Compact both lists before a slot can be reused. In particular a ready
 * entry for a cancelled task must never dispatch a later task in its slot. */
static void ad_scope_release(ad_run *r, int group)
{
    int i, keep = 0;
    for (i = 0; i < r->norder; ++i) {
        int id = r->order[i];
        if (r->tasks[id].group == group) {
#if AD_HAS_FAILURE
            ad_check_observed(r, id);
#endif
            r->tasks[id].state = AD_FREE;
        } else r->order[keep++] = id;
    }
    r->norder = keep;
#if AD_PRIVATE_AWAIT
    for (i = 1; i < r->count; ++i)
        if (r->held[i] == group) r->held[i] = 0;
#endif
    keep = 0;
    for (i = 0; i < r->ready; ++i) {
        int id = r->queue[(r->head + i) % AD_MAX_TASKS];
        if (r->tasks[id].state == AD_READY) {
            r->queue[(r->head + keep) % AD_MAX_TASKS] = id;
            ++keep;
        }
    }
    r->ready = keep;
    ad_release_channels(r, group);
    r->scopes[group].owner = -1;
}

static void ad_scope_leave(ad_run *r, ad_task *t)
{
    int group = t->active;
    if (r->scopes[group].live) {
        --t->pc;
        t->state = AD_DRAIN;
        return;
    }
    t->active = r->scopes[group].previous;
    ad_scope_release(r, group);
}

static uint64_t ad_bit(int id) { return UINT64_C(1) << id; }

#if AD_HAS_COMPLETIONS
/* Only the parent may wait on this cursor. Its frame is stable while
 * parked. The cursor can have more positions than a channel select. */
static void ad_notify_completed(ad_run *r, ad_task *child)
{
    if (!child->group) return;
    ad_task *owner = &r->tasks[child->parent];
    if (owner->state != AD_NEXT) return;
    int id = (int)(child - r->tasks);
    for (int i = 0; i < owner->arms; ++i) {
        if (owner->v[owner->join_id + 1 + i] == id) {
            ad_wake(r, owner);
            return;
        }
    }
}
#endif

/* Creation order is topological even when a new child reuses a lower
 * index. Keep completed ancestors in the traversal. Only scoped edges
 * propagate cancellation. Stop all victims before observing any joins. */
static void ad_cancel_tree(ad_run *r, uint64_t victims)
{
    int i;
    for (i = 0; i < r->norder; ++i) {
        int id = r->order[i];
        ad_task *task = &r->tasks[id];
        if (task->group && (victims & ad_bit(task->parent)))
            victims |= ad_bit(id);
        if (!(victims & ad_bit(id)) || task->state == AD_DONE || task->state == AD_STOPPED)
            continue;
#if AD_HAS_COMPLETIONS
        /* Ticket exhaustion must not interrupt cancellation cleanup. */
        (void)ad_issue_ticket(r, task);
#if AD_PRIVATE_AWAIT
        /* Cancellation is atomic. Public tickets retain creation order,
         * and every unfinished private descendant consumes one too. */
        while (r->pending[id]) ad_finish_await(r, task);
#endif
#endif
        AD_COUNT(cancelled, 1);
        task->state = AD_STOPPED;
        task->deadline = 0;
        ad_drop_fd(r, task);
        ad_member_done(r, task);
#if AD_HAS_COMPLETIONS
        ad_notify_completed(r, task);
#endif
    }
    for (i = 0; i < r->count; ++i) {
        ad_task *waiter = &r->tasks[i];
#if AD_HAS_SETTLEMENT || AD_HAS_CONTINUATION
        if (waiter->state == AD_SETTLE && r->tasks[waiter->join_id].state == AD_STOPPED)
            ad_wake(r, waiter);
#endif
        if (waiter->state == AD_JOIN && r->tasks[waiter->join_id].state == AD_STOPPED) {
            ad_fail(r, AD_CANCELLED, waiter->join_id);
            break;
        }
#if AD_HAS_RACE
        if (waiter->state == AD_RACE) {
            for (int j = 0; j < waiter->arms; ++j) {
                int id = waiter->ids[j];
                if (r->tasks[id].state == AD_STOPPED)
                    ad_fail(r, AD_CANCELLED, id);
            }
        }
#endif
    }
    /* Cancelled owners will never execute their pending leave steps. */
    for (i = 1; i <= AD_MAX_SCOPES; ++i) {
        int owner = r->scopes[i].owner;
        if (owner >= 0 && (victims & ad_bit(owner)))
            ad_scope_release(r, i);
    }
}

static void ad_scope_abort(ad_run *r, ad_task *t, int count)
{
    while (count-- > 0) {
        int group = t->active, i;
        uint64_t victims = 0;
        for (i = 0; i < r->norder; ++i) {
            int id = r->order[i];
            if (r->tasks[id].group == group) victims |= ad_bit(id);
        }
        ad_cancel_tree(r, victims);
        t->active = r->scopes[group].previous;
        ad_scope_release(r, group);
    }
}
#endif

#if AD_HAS_RACE
static void ad_race_decide(ad_run *r, ad_task *t);
#endif

/* Each consumer knows the exact width of the statically typed success.
 * A completed task has no pending transfer. Its idle message words hold
 * either an immutable wide value or the error until the scope releases it.
 * Joining a failure must not observe it before the continuation runs. */
#if defined(__linux__) && defined(__aarch64__) && AD_NO_ALLOC
/* An LLVM 22 tail call to ad_copy can separate the stack guard branch
 * from its comparison beyond the ELF verifier's local proof window. */
__attribute__((disable_tail_calls))
#endif
static void ad_copy_success(const ad_task *child, int32_t *dst, int success)
{
#if AD_HAS_FAILURE
    if (child->failure_width) return;
#endif
    if (success == 1) *dst = child->result;
    else ad_copy(dst, child->message, success);
}

static int ad_result_words(int success, int failure)
{
    return success > failure ? success : failure;
}

static void ad_finish(ad_run *r, ad_task *t, int32_t result)
{
    int i, id = (int)(t - r->tasks);
#if AD_HAS_RACE || AD_HAS_COMPLETIONS
    if (!ad_issue_ticket(r, t)) return;
#endif
    AD_COUNT(completed, 1);
    t->result = result;
    t->state = AD_DONE;
    t->deadline = 0;
    ad_drop_fd(r, t);
#if AD_HAS_SCOPE
    ad_member_done(r, t);
#endif
#if AD_HAS_COMPLETIONS
    ad_notify_completed(r, t);
#endif
    for (i = 0; i < r->count; ++i) {
        ad_task *waiter = &r->tasks[i];
#if AD_HAS_SETTLEMENT || AD_HAS_CONTINUATION
        if (waiter->state == AD_SETTLE && waiter->join_id == id)
            ad_wake(r, waiter);
#endif
        if (waiter->state == AD_JOIN && waiter->join_id == id) {
            ad_copy_success(t, &waiter->v[waiter->dst], waiter->width);
            ad_wake(r, waiter);
        }
    }
#if AD_HAS_RACE
    /* Only the direct parent can be racing this task. Decide before a
     * ready loser gets another dispatch or another chance to consume I/O. */
    ad_task *parent = &r->tasks[t->parent];
    if (parent->state == AD_RACE && !r->error)
        ad_race_decide(r, parent);
#endif
}

static void ad_finish_value(ad_run *r, ad_task *t, const int32_t *payload, int success)
{
    ad_copy(t->message, payload, success);
    ad_finish(r, t, 0);
}

#if AD_HAS_FAILURE
static void ad_finish_error(ad_run *r, ad_task *t, const int32_t *payload, int width)
{
    ad_copy(t->message, payload, width);
    t->failure_width = width;
    ad_finish(r, t, 0);
}

/* The ordinary join already delivered the success value at dst + 1.
 * A failed task retains the original payload even after the first join. */
static void ad_observe_join(ad_run *r, ad_task *t, int id, int dst, int success, int width)
{
    if (id < 0 || id >= r->count || !ad_local(dst) || width < 1 || success < 1 ||
        ad_result_words(success, width) >= AD_LOCALS - dst) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    ad_task *target = &r->tasks[id];
    if (target->state != AD_DONE || (target->failure_width && target->failure_width != width)) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    t->v[dst] = target->failure_width != 0;
    if (target->failure_width) {
        ad_copy(&t->v[dst + 1], target->message, width);
        target->observed = 1;
    }
    int used = target->failure_width ? width : success;
    int padding = ad_result_words(success, width) - used;
    if (padding) ad_zero(&t->v[dst + 1 + used], (size_t)padding * sizeof(int32_t));
}
#endif

#if AD_HAS_RACE
/* AD_RACE borrows the idle channel arm list and payload width for
 * success, and the idle I/O width for the optional error domain. */
static void ad_race_decide(ad_run *r, ad_task *t)
{
    int i, pending = 0, winner = -1;
    uint64_t losers = 0;
    for (i = 0; i < t->arms; ++i) {
        int id = t->ids[i];
        ad_task *child = &r->tasks[id];
        losers |= ad_bit(id);
        if (child->state != AD_DONE) {
            pending = 1;
            continue;
        }
#if AD_HAS_FAILURE
        if (child->failure_width) {
            if (child->failure_width != t->width) {
                ad_fail(r, AD_INVALID, id);
                return;
            }
            child->observed = 1;
            continue;
        }
#endif
        if (winner < 0 || child->ticket < r->tasks[winner].ticket)
            winner = id;
    }
    if (winner < 0 && pending) return;

    /* Withdraw this wait before stopping the entire losing forest. A
     * surviving external waiter still observes the usual cancellation. */
    t->state = AD_RUNNING;
    if (winner >= 0) {
        losers &= ~ad_bit(winner);
        if (t->width) {
            t->v[t->dst] = 0;
            if (t->width > t->message_width)
                ad_zero(&t->v[t->dst + 1 + t->message_width],
                        (size_t)(t->width - t->message_width) * sizeof(int32_t));
        }
        ad_copy_success(&r->tasks[winner], &t->v[t->dst + (t->width != 0)], t->message_width);
    }
#if AD_HAS_FAILURE
    else {
        /* All failed. Argument order, not timing, selects the error. */
        ad_observe_join(r, t, t->ids[0], t->dst, t->message_width, t->width);
    }
#endif
    ad_cancel_tree(r, losers);
    if (!r->error) ad_wake(r, t);
}

static void ad_first_success(ad_run *r, ad_task *t, const int *ids, int arms, int dst, int success, int width)
{
    int i, owner = (int)(t - r->tasks);
    uint64_t seen = 0;
    if (!t->active || !ids || arms < 2 || arms > AD_ARMS ||
        !ad_local(dst) || success < 1 || width < 0 ||
        ad_result_words(success, width) > AD_LOCALS - dst - (width != 0)) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    for (i = 0; i < arms; ++i) {
        int id = ids[i];
        if (id <= 0 || id >= r->count || (seen & ad_bit(id)) ||
            r->tasks[id].state == AD_FREE || r->tasks[id].parent != owner ||
            r->tasks[id].group != t->active) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        if (r->tasks[id].state == AD_STOPPED) {
            ad_fail(r, AD_CANCELLED, id);
            return;
        }
        seen |= ad_bit(id);
        t->ids[i] = id;
    }
    t->arms = arms;
    t->dst = dst;
    t->width = width;
    t->message_width = success;
    t->state = AD_RACE;
    ad_race_decide(r, t);
}
#endif

#if AD_HAS_CONTINUATION
/* A continuation is an ordinary sibling with one extra entry step. Never
 * run user code on the predecessor's stack or retain a pointer to its frame. */
static void ad_then(ad_run *r, ad_task *t, int id, int dst, int success, int width, int next)
{
    int self = (int)(t - r->tasks);
    if (id <= 0 || id >= r->count || id == self || !t->group ||
        !ad_local(dst) || success < 1 || success > AD_LOCALS - dst || width < 0 || width >= AD_LOCALS) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    ad_task *source = &r->tasks[id];
    if (source->state == AD_FREE || source->group != t->group || source->parent != t->parent) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    if (source->state == AD_STOPPED) {
        ad_cancel_tree(r, ad_bit(self));
        return;
    }
    if (source->state != AD_DONE) {
        t->join_id = id;
        t->state = AD_SETTLE;
        return;
    }
#if AD_HAS_FAILURE
    if (source->failure_width) {
        if (source->failure_width != width) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        source->observed = 1;
        ad_finish_error(r, t, source->message, width);
        return;
    }
#endif
    ad_copy_success(source, &t->v[dst], success);
    t->pc = next;
}
#endif

#if AD_HAS_SETTLEMENT || AD_HAS_COMPLETIONS
static ad_task *ad_settlement_child(ad_run *r, ad_task *t, int id, int width)
{
    if (!t->active || id <= 0 || id >= r->count || r->tasks[id].state == AD_FREE ||
        r->tasks[id].parent != (int)(t - r->tasks) || r->tasks[id].group != t->active) {
        ad_fail(r, AD_INVALID, id);
        return NULL;
    }
    ad_task *child = &r->tasks[id];
#if AD_HAS_FAILURE
    if (child->failure_width && child->failure_width != width) {
        ad_fail(r, AD_INVALID, id);
        return NULL;
    }
#else
    (void)width;
#endif
    return child;
}

/* Only delivery observes a failure. Scanning pending positions and
 * validating a new cursor must leave the scope's error check intact. */
static void ad_settlement_row(ad_task *child, int32_t *row, int success, int width)
{
    ad_zero(row, (size_t)(1 + ad_result_words(success, width)) * sizeof(*row));
    if (child->state == AD_STOPPED) {
        row[0] = width ? 2 : 1;
#if AD_HAS_FAILURE
    } else if (child->failure_width) {
        row[0] = 1;
        ad_copy(row + 1, child->message, width);
        child->observed = 1;
#endif
    } else {
        ad_copy_success(child, row + 1, success);
    }
}
#endif

#if AD_HAS_SETTLEMENT
/* All children remain runnable while the collector waits on one live member. */
static int ad_all_settled(ad_run *r, ad_task *t, const int *ids, int count, int dst, int success, int width)
{
    int i, pending = -1;
    if (!ids || count <= 0 || !ad_local(dst) || success < 1 || success >= AD_LOCALS || width < 0 || width >= AD_LOCALS) {
        ad_fail(r, AD_INVALID, 0);
        return 0;
    }
    int stride = 1 + ad_result_words(success, width);
    if (count > (AD_LOCALS - dst) / stride) {
        ad_fail(r, AD_INVALID, count);
        return 0;
    }
    for (i = 0; i < count; ++i) {
        ad_task *child = ad_settlement_child(r, t, ids[i], width);
        if (!child) return 0;
        if (child->state != AD_DONE && child->state != AD_STOPPED && pending < 0)
            pending = ids[i];
    }
    if (pending >= 0) {
        t->join_id = pending;
        t->state = AD_SETTLE;
        return 0;
    }
    for (i = 0; i < count; ++i)
        ad_settlement_row(&r->tasks[ids[i]], &t->v[dst + i * stride], success, width);
    return 1;
}
#endif

#if AD_HAS_COMPLETIONS
static void ad_as_completed(ad_run *r, ad_task *t, const int *ids, int count, int base, int width)
{
    if (!ids || !ad_local(base) || count <= 0 || count >= AD_LOCALS - base) {
        ad_fail(r, AD_INVALID, count);
        return;
    }
    t->v[base] = count;
    for (int i = 0; i < count; ++i) {
        if (!ad_settlement_child(r, t, ids[i], width)) return;
        t->v[base + 1 + i] = ids[i];
    }
}

static int ad_next_completed(ad_run *r, ad_task *t, int base, int count, int dst, int success, int width)
{
    if (!ad_local(base) || count <= 0 || count >= AD_LOCALS - base || !ad_local(dst) ||
        success < 1 || width < 0 || ad_result_words(success, width) > AD_LOCALS - dst - 2 ||
        t->v[base] <= 0 || t->v[base] > count) {
        ad_fail(r, AD_INVALID, count);
        return 0;
    }
    int32_t *ids = &t->v[base + 1];
    int index = -1;
    ad_task *first = NULL;
    for (int i = 0; i < count; ++i) {
        if (!ids[i]) continue;
        ad_task *child = ad_settlement_child(r, t, ids[i], width);
        if (!child) return 0;
        /* Repeated handles share a ticket. Take their positions in order. */
        if ((child->state == AD_DONE || child->state == AD_STOPPED) &&
            (!first || child->ticket < first->ticket)) {
            first = child;
            index = i;
        }
    }
    if (!first) {
        t->join_id = base;
        t->arms = count;
        t->state = AD_NEXT;
        return 0;
    }
    t->v[dst] = index;
    ad_settlement_row(first, &t->v[dst + 1], success, width);
    ids[index] = 0;
    --t->v[base];
    return 1;
}
#endif

static void ad_join(ad_run *r, ad_task *t, int id, int dst, int success, int32_t ms)
{
    ad_task *target;
    if (id < 0 || id >= r->count || id == (int)(t - r->tasks) ||
        !ad_local(dst) || success < 1 || success > AD_LOCALS - dst || ms < -1) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    target = &r->tasks[id];
    if (target->state == AD_FREE) {
        ad_fail(r, AD_INVALID, id);
    } else if (target->state == AD_DONE) {
        ad_copy_success(target, &t->v[dst], success);
    } else if (target->state == AD_STOPPED) {
        ad_fail(r, AD_CANCELLED, id);
    } else if (ms != 0) {
        /* Timed joins already own a typed fallback snapshot at dst. */
        if (!ad_deadline(r, t, ms))
            return;
        t->width = success;
        t->dst = dst;
        t->join_id = id;
        t->state = AD_JOIN;
    }
}

static void ad_cancel(ad_run *r, ad_task *t, int id)
{
    (void)t;
    if (id < 0 || id >= r->count || r->tasks[id].state == AD_FREE) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
#if AD_HAS_SCOPE
    ad_cancel_tree(r, ad_bit(id));
#else
    int i;
    ad_task *target = &r->tasks[id];
    if (target->state == AD_DONE || target->state == AD_STOPPED)
        return;
    AD_COUNT(cancelled, 1);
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
#endif
}

static void ad_sleep(ad_run *r, ad_task *t, int32_t ms)
{
    if (ms < 0) {
        ad_fail(r, AD_INVALID, 0);
        return;
    }
    if (ms == 0)
        return;
    if (ad_deadline(r, t, ms))
        t->state = AD_SLEEP;
}

#if AD_HAS_WATCHES
/* A number reported lost may already have been reused. Never close it. */
static void ad_lost_fd(ad_run *r, int id)
{
    r->fds[id] = -1;
    r->owners[id] = -1;
    ad_fail(r, AD_LOST, EBADF);
}

static int ad_io_owned(ad_run *r, ad_task *t, int id)
{
    if (id < 0 || id >= r->nfds || r->owners[id] != (int)(t - r->tasks) ||
        r->fds[id] < 0) {
        ad_fail(r, AD_INVALID, id);
        return 0;
    }
    return 1;
}
#endif

#if AD_HAS_READ
/* Width zero selects buffered input. The scalar accumulator is unused
 * in that state, so it can hold the transfer mode across suspensions. */
enum { AD_READ_PREFIX = 0, AD_READ_EXACT = 1,
       AD_READ_OWNED_PREFIX = 2, AD_READ_OWNED_EXACT = 3, AD_READ_RECORD = 4,
       AD_READ_FRAGMENT = 5 };

#if AD_HAS_RECORD_READ || AD_HAS_FRAGMENTS
enum { AD_RECORD_ITEM, AD_RECORD_ERROR, AD_RECORD_END };
#endif
#if AD_HAS_CSV || AD_HAS_FRAGMENTS
#include "csv.c"
#endif
#if AD_HAS_FRAGMENTS
#include "fragments.c"
#endif
#if AD_HAS_RECORD_READ

/* The success payload is a borrowed (offset, length). The fourth word
 * points past the delimiter, or marks a final unterminated record. Scan
 * only fresh bytes, even when a record arrives one byte at a time. */
static int ad_record_find(const uint8_t *data, int base, int scan, int size,
                          int separator, int32_t *out)
{
#if AD_HAS_CSV
    if (separator == AD_CSV) return ad_csv_scan(data, base, scan, size, out);
#endif
    int stop = separator < 0 ? 10 : separator;
    while (scan < size && data[scan] != stop) ++scan;
    if (scan == size) return 0;
    out[0] = AD_RECORD_ITEM;
    out[1] = base;
    out[2] = scan - base - (separator < 0 && scan > base && data[scan - 1] == 13);
    out[3] = scan + 1;
    return 1;
}

/* A full payload may still end at EOF, LF, CRLF or a raw delimiter.
 * For that decision the read targets one byte of existing scalar scratch.
 * have == capacity + 1 encodes a pending CR, never an addressable byte. */
static void ad_record_result(ad_run *r, ad_task *t, const uint8_t *data, int n, int error)
{
    int32_t *out = &t->v[t->dst];
    int separator = out[1], have = t->have, capacity = t->read_capacity;
    if (error) {
        out[0] = AD_RECORD_ERROR;
        out[1] = 1; /* RecordError::Failed */
        out[2] = error;
        out[3] = have;
    } else if (n && have < capacity) {
        t->read_count = t->have = have + n;
        if (!ad_record_find(data - have, 0, have, have + n, separator, out)) return;
#if AD_HAS_CSV
    } else if (separator == AD_CSV) {
        if (!ad_csv_tail(t, data, n, out)) return;
#endif
    } else if (n && *data == (separator < 0 ? 10 : separator)) {
        const uint8_t *p = ad_slice_data(r, t, 0, capacity);
        if (!p) return;
        out[0] = AD_RECORD_ITEM;
        out[1] = 0;
        out[2] = capacity - (separator < 0 && have == capacity && p[capacity - 1] == 13);
        out[3] = capacity;
    } else if (n && separator < 0 && have == capacity && *data == 13) {
        ++t->have;
        return;
    } else if (n || have > capacity) {
        out[0] = AD_RECORD_ERROR;
        out[1] = 0; /* RecordError::TooLong */
        out[2] = capacity;
        out[3] = 0;
    } else {
        out[0] = have ? AD_RECORD_ITEM : AD_RECORD_END;
        out[1] = 0;
        out[2] = have;
        out[3] = -1;
    }
    t->io_id = -1;
    ad_wake(r, t);
}
#endif

#if AD_HAS_EXACT_READ
/* Match the scheduled Outcome(Int32, ExactReadError) layout. Only the
 * current attempt sees a pool address. Publish the initialized prefix and
 * the entire padded outcome together before rejoining the ready queue. */
static void ad_exact_result(ad_run *r, ad_task *t, int error)
{
    enum { END = 0, TRUNCATED = 1, FAILED = 2 };
    int32_t *out = &t->v[t->dst];
#if AD_HAS_OWNED_BUFFER
    if (t->prefix == AD_READ_OWNED_EXACT) {
        int have = t->have;
        int tag, field0, field1;
        if (error) {
            tag = FAILED;
            field0 = error;
            field1 = have;
        } else if (have < t->read_limit) {
            tag = have ? TRUNCATED : END;
            field0 = have;
            field1 = 0;
        } else {
            t->read_count = have;
            t->io_id = -1;
            out[0] = 0;
            out[1] = have;
            out[2] = out[3] = out[4] = 0;
            ad_wake(r, t);
            return;
        }
        ad_buffer_release(r, t);
        t->io_id = -1;
        out[0] = 1;
        out[1] = 1;
        out[2] = tag;
        out[3] = field0;
        out[4] = field1;
        ad_wake(r, t);
        return;
    }
#endif
    if (error) {
        out[0] = 1;
        out[1] = FAILED;
        out[2] = error;
        out[3] = t->have;
    } else if (t->have < t->read_limit) {
        out[0] = 1;
        out[1] = t->have ? TRUNCATED : END;
        out[2] = t->have;
        out[3] = 0;
    } else {
        out[0] = 0;
        out[1] = t->have;
        out[2] = out[3] = 0;
    }
    t->read_count = t->have;
    t->io_id = -1;
    ad_wake(r, t);
}
#endif

#if AD_HAS_READ_BUFFER && AD_HAS_OWNED_BUFFER
/* Failed owned prefix reads relinquish storage before publishing the error. */
static void ad_owned_prefix_error(ad_run *r, ad_task *t, int error)
{
    int32_t *out = &t->v[t->dst];
    ad_buffer_release(r, t);
    t->io_id = -1;
    out[0] = 1;
    out[1] = 1;
    out[2] = 0;
    out[3] = error;
    ad_wake(r, t);
}
#endif

/* One nonblocking read per attempt keeps a busy descriptor from starving
 * other tasks. A partially read value remains owned by this task.
 */
static void ad_read_progress(ad_run *r, ad_task *t)
{
    unsigned char bytes[3];
    ssize_t n;
    int i, id = t->io_id;
    if (!ad_io_owned(r, t, id))
        return;
#if AD_HAS_READ_BUFFER
    unsigned char *data = bytes;
    int limit = t->width - t->have;
    if (!t->width) {
        limit = t->read_limit;
#if AD_HAS_OWNED_BUFFER
        if (t->read_capacity < 1 || limit < 1 || limit > t->read_capacity) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        if (t->owned_buffer) {
            data = t->owned_buffer;
        } else {
            if (t->read_capacity > AD_POOL_BYTES ||
                t->read_base < AD_POOL_WORDS - r->read_words ||
                t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4) {
                ad_fail(r, AD_INVALID, id);
                return;
            }
            data = (unsigned char *)&r->pool + 4 * t->read_base;
        }
#else
        if (t->read_capacity < 1 || t->read_capacity > AD_POOL_BYTES || limit < 1 || limit > t->read_capacity ||
            t->read_base < AD_POOL_WORDS - r->read_words ||
            t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        data = (unsigned char *)&r->pool + 4 * t->read_base;
#endif
#if AD_HAS_RECORD_READ
        if (t->prefix == AD_READ_RECORD) {
            if (t->have < 0 || t->have > limit + 1) {
                ad_fail(r, AD_INVALID, id);
                return;
            }
            if (t->have >= limit) {
                data = bytes;
                limit = 1;
            } else {
                data += t->have;
                limit -= t->have;
            }
        }
#endif
#if AD_HAS_EXACT_READ
        if (t->prefix == AD_READ_EXACT
#if AD_HAS_OWNED_BUFFER
            || t->prefix == AD_READ_OWNED_EXACT
#endif
        ) {
            if (t->have < 0 || t->have >= limit) {
                ad_fail(r, AD_INVALID, id);
                return;
            }
            data += t->have;
            limit -= t->have;
        }
#endif
    }
#if AD_REPLAY
    n = t->width ? ad_replay_transfer(r, id, data, NULL) : ad_replay_read_into(r, id, data, limit);
#else
    n = ad_sys_read(r->fds[id], data, (size_t)limit);
#endif
#elif AD_REPLAY
    n = ad_replay_transfer(r, id, bytes, NULL);
#else
    n = ad_sys_read(r->fds[id], bytes, (size_t)(t->width - t->have));
#endif
    AD_COUNT(read_calls, 1);
    AD_COUNT(read_bytes, n > 0 ? n : 0);
    AD_COUNT(read_eof, n == 0);
    AD_COUNT(read_retries, n == -EAGAIN || n == -EWOULDBLOCK || n == -EINTR);
    if (n < 0) {
        int e = AD_ERROR(n);
        if (e == EINTR || e == EAGAIN || e == EWOULDBLOCK)
            return;
        if (e == EBADF)
            ad_lost_fd(r, id);
#if AD_HAS_FRAGMENTS
        else if (!t->width && t->prefix == AD_READ_FRAGMENT)
            ad_fragment_refill(r, t, 0, e);
#endif
#if AD_HAS_RECORD_READ
        else if (!t->width && t->prefix == AD_READ_RECORD)
            ad_record_result(r, t, NULL, 0, e);
#endif
#if AD_HAS_EXACT_READ
        else if (!t->width && t->prefix == AD_READ_EXACT)
            ad_exact_result(r, t, e);
#if AD_HAS_READ_BUFFER && AD_HAS_OWNED_BUFFER
        else if (!t->width && t->prefix == AD_READ_OWNED_EXACT)
            ad_exact_result(r, t, e);
        else if (!t->width && t->prefix == AD_READ_OWNED_PREFIX)
            ad_owned_prefix_error(r, t, e);
#endif
#endif
        else
            ad_fail(r, AD_IO, e);
        return;
    }
#if AD_HAS_READ_BUFFER
    if (!t->width) {
        if (n > limit) {
            ad_fail(r, AD_IO, EIO);
            return;
        }
#if AD_HAS_FRAGMENTS
        if (t->prefix == AD_READ_FRAGMENT) {
            ad_fragment_refill(r, t, (int)n, 0);
            return;
        }
#endif
#if AD_HAS_RECORD_READ
        if (t->prefix == AD_READ_RECORD) {
            ad_record_result(r, t, data, (int)n, 0);
            return;
        }
#endif
#if AD_HAS_EXACT_READ
        if (t->prefix == AD_READ_EXACT
#if AD_HAS_OWNED_BUFFER
            || t->prefix == AD_READ_OWNED_EXACT
#endif
        ) {
            t->have += (int)n;
            if (!n || t->have == t->read_limit) ad_exact_result(r, t, 0);
            return;
        }
#endif
#if AD_HAS_OWNED_BUFFER
        if (t->prefix == AD_READ_OWNED_PREFIX) {
            int32_t *out = &t->v[t->dst];
            t->read_count = (int)n;
            t->io_id = -1;
            out[0] = 0;
            out[1] = (int)n;
            out[2] = out[3] = 0;
            ad_wake(r, t);
            return;
        }
#endif
        t->v[t->dst] = t->read_count = (int)n;
        t->io_id = -1;
        ad_wake(r, t);
        return;
    }
#endif
    if (n == 0) {
        if (t->have) {
            ad_fail(r, AD_SHORT, t->have);
        } else {
            t->v[t->dst] = -1;
            t->io_id = -1;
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
        t->io_id = -1;
        ad_wake(r, t);
    }
}

#if AD_HAS_READ_BUFFER
static void ad_read_into(ad_run *r, ad_task *t, int id, int dst, int limit, int mode)
{
    if (!ad_io_owned(r, t, id)) return;
    if (!(ad_slot_access(id) & 1) || !ad_local(dst)) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
#if AD_HAS_OWNED_BUFFER
    if (t->read_capacity < 1 || limit < 1 || limit > t->read_capacity ||
        (!t->owned_buffer && t->read_capacity > AD_POOL_BYTES)) {
#else
    if (t->read_capacity < 1 || t->read_capacity > AD_POOL_BYTES || limit < 1 || limit > t->read_capacity) {
#endif
        ad_fail(r, AD_INVALID, limit);
        return;
    }
#if AD_HAS_FRAGMENTS
    if (mode == AD_READ_FRAGMENT) {
        if (limit != t->read_capacity || dst > AD_LOCALS - AD_FRAGMENT_WORDS) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        t->have = t->read_count = 0;
    } else
#endif
#if AD_HAS_RECORD_READ
    if (mode == AD_READ_RECORD) {
        if (limit != t->read_capacity || dst > AD_LOCALS - 4) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        t->have = t->read_count;
    } else
#endif
    {
#if AD_HAS_OWNED_BUFFER
        if ((mode != AD_READ_PREFIX && mode != AD_READ_EXACT
             && mode != AD_READ_OWNED_PREFIX && mode != AD_READ_OWNED_EXACT
            ) || ((mode == AD_READ_EXACT || mode == AD_READ_OWNED_PREFIX) && dst > AD_LOCALS - 4)
            || (mode == AD_READ_OWNED_EXACT && dst > AD_LOCALS - 5)
            || ((mode == AD_READ_OWNED_PREFIX || mode == AD_READ_OWNED_EXACT) && !t->owned_buffer)
        ) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
#elif AD_HAS_EXACT_READ
        if (mode != AD_READ_PREFIX && (mode != AD_READ_EXACT || dst > AD_LOCALS - 4)) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
#else
        (void)mode;
#endif
        t->have = t->read_count = 0;
    }
#if AD_HAS_RECORD_READ || AD_HAS_FRAGMENTS || AD_HAS_EXACT_READ || AD_HAS_OWNED_BUFFER
    t->prefix = (uint32_t)mode;
#endif
    t->io_id = id;
    t->dst = dst;
    t->read_limit = limit;
    t->width = 0;
    t->state = AD_READ;
    ad_read_progress(r, t);
    if (t->state == AD_READ) ad_watch_io(r, t);
}
#endif

#if AD_HAS_RECORD_READ
/* Consume buffered records by offset. Move an unfinished suffix only
 * once, just before a refill, after the previous block's loan ends. */
static void ad_record_next(ad_run *r, ad_task *t, int id, int dst, int separator)
{
    if (!ad_local(dst) || dst > AD_LOCALS - 4 || separator > 255 ||
#if AD_HAS_CSV
        separator < AD_CSV ||
#else
        separator < -1 ||
#endif
        t->read_capacity < 1 || t->read_capacity > AD_POOL_BYTES
#if AD_HAS_OWNED_BUFFER
        || t->owned_buffer
#endif
    ) {
        ad_fail(r, AD_INVALID, dst);
        return;
    }
    int32_t *out = &t->v[dst];
    int base = out[3], size = t->read_count;
    if (base == -1) {
        out[0] = AD_RECORD_END;
        return;
    }
    if (base < 0 || base > size) {
        ad_fail(r, AD_INVALID, base);
        return;
    }
    const uint8_t *data = ad_slice_data(r, t, 0, size);
    if (r->error || ad_record_find(data, base, base, size, separator, out)) return;
    if (base) {
        volatile uint8_t *p = (uint8_t *)&r->pool + 4 * t->read_base;
        for (int i = base; i < size; ++i) p[i - base] = data[i];
        t->read_count -= base;
    }
    out[1] = separator;
    ad_read_into(r, t, id, dst, t->read_capacity, AD_READ_RECORD);
}
#endif

#if AD_HAS_READ_BUFFER && AD_HAS_OWNED_BUFFER
static void ad_owned_allocation_error(ad_task *t, int dst, int exact, int tag, int capacity)
{
    int32_t *out = &t->v[dst];
    out[0] = 1;
    out[1] = 0;
    out[2] = tag;
    out[3] = capacity;
    if (exact) out[4] = 0;
}

static void ad_owned_read(ad_run *r, ad_task *t, int id, int dst, int limit, int exact)
{
    int allocation;
    if (exact != 0 && exact != 1) {
        ad_fail(r, AD_INVALID, exact);
        return;
    }
#if !AD_HAS_EXACT_READ
    if (exact) {
        ad_fail(r, AD_INVALID, exact);
        return;
    }
#endif
    if (!ad_io_owned(r, t, id)) return;
    if (!(ad_slot_access(id) & 1) || !ad_local(dst) ||
        dst > AD_LOCALS - (exact ? 5 : 4)) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    allocation = ad_owned_allocate(t, limit);
    if (allocation == 3) {
        ad_fail(r, AD_INVALID, limit);
        return;
    }
    if (allocation) {
        ad_owned_allocation_error(t, dst, exact, allocation == 1 ? 0 : 1, limit);
        return;
    }
    ad_read_into(r, t, id, dst, limit,
                 exact ? AD_READ_OWNED_EXACT : AD_READ_OWNED_PREFIX);
}
#endif

static void ad_read(ad_run *r, ad_task *t, int id, int width, int dst)
{
    if (!ad_io_owned(r, t, id))
        return;
    if (!(ad_slot_access(id) & 1) || width < 1 || width > 3 || !ad_local(dst)) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    t->io_id = id;
    t->width = width;
    t->dst = dst;
    t->have = 0;
    t->prefix = 0;
    t->state = AD_READ;
    ad_read_progress(r, t);
    if (t->state == AD_READ) ad_watch_io(r, t);
}
#endif

#if AD_HAS_WRITE
#if AD_HAS_WRITE_ALL
/* Outcome(Int32, WriteError). A failure carries the Failed tag (zero),
 * errno and the number of bytes committed by this invocation only. */
static void ad_write_result(ad_run *r, ad_task *t, int error)
{
    int32_t *out = &t->v[t->dst];
    out[0] = error != 0;
    out[1] = error ? 0 : t->have;
    out[2] = error;
    out[3] = error ? t->have : 0;
    t->io_id = -1;
    ad_wake(r, t);
}
#endif

/* At most one write per attempt. SIGPIPE policy belongs to the host. */
static void ad_write_progress(ad_run *r, ad_task *t)
{
#if AD_HAS_WRITE_ALL
    unsigned char packed[3], *bytes = packed;
#else
    unsigned char bytes[3];
#endif
    ssize_t n;
    int i, id = t->io_id, remaining = t->width - t->have;
    if (!ad_io_owned(r, t, id))
        return;
#if AD_HAS_WRITE_ALL
    if (!t->width) {
        /* Only this attempt sees an address. A sibling may have moved
         * the live reservation while this writer was parked. */
        int length = t->read_limit;
#if AD_HAS_OWNED_BUFFER
        if (t->read_capacity < 1 || t->read_count < 0 || t->read_count > t->read_capacity ||
            t->prefix > (uint32_t)t->read_count ||
            length < 0 || length > t->read_count - (int)t->prefix ||
            t->have < 0 || t->have > length) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        remaining = length - t->have;
        if (!remaining) {
            ad_write_result(r, t, 0);
            return;
        }
        if (t->owned_buffer) {
            bytes = t->owned_buffer + t->prefix + t->have;
        } else {
            if (t->read_capacity > AD_POOL_BYTES ||
                t->read_base < AD_POOL_WORDS - r->read_words ||
                t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4) {
                ad_fail(r, AD_INVALID, id);
                return;
            }
            bytes = (unsigned char *)&r->pool + 4 * t->read_base + t->prefix + t->have;
        }
#else
        if (t->read_capacity < 1 || t->read_capacity > AD_POOL_BYTES ||
            t->read_base < AD_POOL_WORDS - r->read_words ||
            t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4 ||
            t->read_count < 0 || t->read_count > t->read_capacity ||
            t->prefix > (uint32_t)t->read_count ||
            length < 0 || length > t->read_count - (int)t->prefix ||
            t->have < 0 || t->have > length) {
            ad_fail(r, AD_INVALID, id);
            return;
        }
        remaining = length - t->have;
        if (!remaining) {
            ad_write_result(r, t, 0);
            return;
        }
        bytes = (unsigned char *)&r->pool + 4 * t->read_base + t->prefix + t->have;
#endif
    } else
#endif
    {
        for (i = 0; i < remaining; ++i)
            bytes[i] = (unsigned char)(t->prefix >> (8 * (remaining - i - 1)));
    }
#if AD_REPLAY
#if AD_HAS_WRITE_ALL
    n = t->width ? ad_replay_transfer(r, id, NULL, bytes) : ad_replay_write_all(r, id, bytes, remaining);
    if (r->error) return;
#else
    n = ad_replay_transfer(r, id, NULL, bytes);
#endif
#else
    n = ad_sys_write(r->fds[id], bytes, (size_t)remaining);
#endif
    AD_COUNT(write_calls, 1);
    AD_COUNT(write_bytes, n > 0 ? n : 0);
    if (n < 0) {
        int e = AD_ERROR(n);
        if (e == EINTR || e == EAGAIN || e == EWOULDBLOCK)
            return;
        if (e == EBADF)
            ad_lost_fd(r, id);
#if AD_HAS_WRITE_ALL
        else if (!t->width)
            ad_write_result(r, t, e);
#endif
        else
            ad_fail(r, AD_IO, e);
        return;
    }
#if AD_HAS_WRITE_ALL
    if (!n && !t->width) {
        ad_write_result(r, t, EIO);
        return;
    }
#endif
    if (n == 0 || n > remaining) {
        ad_fail(r, AD_IO, EIO);
        return;
    }
    t->have += (int)n;
#if AD_HAS_WRITE_ALL
    if (!t->width) {
        if (n == remaining) ad_write_result(r, t, 0);
        return;
    }
#endif
    if (t->have == t->width) {
        t->v[t->dst] = t->width;
        t->io_id = -1;
        ad_wake(r, t);
    }
}

#if AD_HAS_WRITE_ALL
/* Width zero selects the borrowed view. While writing, the packed
 * accumulator and read limit are free to hold its offset and length. */
static void ad_write_all(ad_run *r, ad_task *t, int id, int offset, int length, int dst)
{
    if (!ad_io_owned(r, t, id)) return;
    if (!(ad_slot_access(id) & 2) || !ad_local(dst) || dst > AD_LOCALS - 4) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    t->io_id = id;
    t->dst = dst;
    t->prefix = (uint32_t)offset;
    t->read_limit = length;
    t->width = t->have = 0;
    t->state = AD_WRITE;
    ad_write_progress(r, t);
    if (t->state == AD_WRITE && !r->error) ad_watch_io(r, t);
}
#endif

static void ad_write(ad_run *r, ad_task *t, int id, int32_t value, int width, int dst)
{
    if (!ad_io_owned(r, t, id))
        return;
    if (!(ad_slot_access(id) & 2) || width < 1 || width > 3 || !ad_local(dst) ||
        value < 0 || (uint32_t)value >= (UINT32_C(1) << (8 * width))) {
        ad_fail(r, AD_INVALID, id);
        return;
    }
    t->io_id = id;
    t->width = width;
    t->dst = dst;
    t->have = 0;
    t->prefix = (uint32_t)value;
    t->state = AD_WRITE;
    ad_write_progress(r, t);
    if (t->state == AD_WRITE) ad_watch_io(r, t);
}
#endif

#if AD_HAS_TIMER
/* Expire timers before service and before each dispatch. The nearest deadline
 * is absolute, so interruptions and ready tasks cannot extend a timeout.
 */
static uint64_t ad_expire(ad_run *r)
{
    uint64_t now = 0, next = 0;
    int i;
#if AD_HAS_SCOPE
    for (i = 0; i < r->norder; ++i) {
        ad_task *t = &r->tasks[r->order[i]];
#else
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
#endif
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
                if (t->receive_mode != AD_RECV_LISTEN)
                    ad_copy(&t->v[t->dst], t->message, t->message_width);
                t->selected = -1;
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

#else
static uint64_t ad_expire(ad_run *r) { (void)r; return 0; }
#endif

#if AD_HAS_TIMER || AD_HAS_WATCHES
#if AD_PROFILE
/* One observation may advance several tasks, or transfer a prefix before
 * a later descriptor fails. Count the union once, including wait errors
 * that have no corresponding readiness bit. */
static void ad_profile_sample(ad_run *r, int ms, int active, int progress)
{
    if (ms) return;
    AD_COUNT(nonblocking_active, active);
    AD_COUNT(nonblocking_progress, progress);
    AD_COUNT(nonblocking_errors, r->error != AD_OK);
    AD_COUNT(nonblocking_useful, progress || r->error != AD_OK);
}
#else
#define ad_profile_sample(r, ms, active, progress)
#endif

/* Poll with zero timeout while tasks are runnable. Only an empty ready
 * queue permits a blocking poll. The scheduler can also request an
 * immediate poll when a listener has local work to arbitrate. EINTR returns
 * to the scheduler so it can recompute the absolute deadline and service
 * other work. Only a successful reactor sample with no active events
 * returns true. Interrupts, fallback and stale tags never qualify. */
static int ad_poll(ad_run *r, uint64_t next, int immediate)
{
    int n = 0, ms = 0, rc;
#if AD_HAS_WATCHES
    /* A slot has a single owner. A listener can watch each direction
     * once, while a transfer always waits on exactly one direction. */
    enum { capacity = AD_HAS_MUX_IO ? 2 * AD_MAX_FDS : AD_MAX_TASKS };
    struct pollfd watches[capacity];
    int ids[capacity];
#if AD_HAS_MUX_IO || AD_REACTOR
    int fdids[capacity];
#endif
#if AD_REACTOR
    uint64_t reading = 0, writing = 0;
#endif
#if AD_HAS_MUX_IO
    int arms[capacity];
#endif
    /* A timer can still require a blocking poll with no descriptors. */
    int i, slots = r->io_waiters ? r->count : 0;
    for (i = 0; i < slots; ++i) {
        ad_task *t = &r->tasks[i];
        AD_COUNT(poll_slots, 1);
        int count = 1;
        short transfer = 0;
#if AD_HAS_READ
        if (t->state == AD_READ) transfer = POLLIN;
#endif
#if AD_HAS_WRITE
        if (t->state == AD_WRITE) transfer = POLLOUT;
#endif
        if (!transfer) {
#if AD_HAS_MUX_IO
            if (!ad_mux_parked(t) || !t->have) continue;
            count = t->arms;
#else
            continue;
#endif
        }
        for (int arm = 0; arm < count; ++arm) {
            int id = t->io_id;
            short events = transfer;
#if AD_HAS_MUX_IO
            if (!transfer) {
                int kind = AD_M_KIND(t, arm);
                if (kind != AD_M_READ && kind != AD_M_WRITE) continue;
                events = kind == AD_M_READ ? POLLIN : POLLOUT;
                id = t->v[AD_M_SLOT(t, arm)];
            }
#endif
            if (!ad_io_owned(r, t, id)) return 0;
            if (n >= capacity) {
                ad_fail(r, AD_LIMIT, n);
                return 0;
            }
            watches[n].fd = r->fds[id];
            watches[n].events = events;
            watches[n].revents = 0;
            ids[n] = i;
#if AD_HAS_MUX_IO || AD_REACTOR
            fdids[n] = id;
#endif
#if AD_REACTOR
            if (events == POLLIN) reading |= UINT64_C(1) << id;
            else writing |= UINT64_C(1) << id;
#endif
#if AD_HAS_MUX_IO
            arms[n] = transfer ? -1 : arm;
#endif
            ++n;
        }
    }
#endif
#if AD_REACTOR
    /* Reconcile subscriptions before sampling the remaining timer budget. */
    int reactor = n ? ad_reactor_prepare(r, reading, writing, immediate) : 0;
    if (reactor < 0) return 0;
#endif
    if (!immediate) {
#if AD_HAS_TIMER
        if (next) {
            uint64_t now = ad_now(r), delta, rounded;
            if (!now)
                return 0;
            delta = next > now ? next - now : 0;
            rounded = delta / UINT64_C(1000000) +
                      (delta % UINT64_C(1000000) != 0);
            ms = rounded > INT_MAX ? INT_MAX : (int)rounded;
        } else
#endif
        {
            ms = -1;
        }
    }
#if !AD_HAS_TIMER
    (void)next;
#endif
    if (!n && ms == 0)
        return 0;
    AD_COUNT(poll_calls, 1);
    AD_COUNT(blocking_polls, ms != 0);
#if AD_PROFILE
    int active = 0, progress = 0;
#if AD_HAS_WATCHES
    AD_COUNT(nonblocking_slots, ms == 0 ? slots : 0);
#endif
#endif
#if AD_REPLAY
#if AD_HAS_WATCHES
    rc = ad_replay_poll(r, watches, n, ms);
#else
    rc = ad_replay_poll(r, NULL, 0, ms);
#endif
#elif AD_HAS_WATCHES
#if AD_REACTOR
    if (reactor) {
        rc = ad_reactor_wait(r, watches, fdids, n, ms);
    } else
#endif
    {
        rc = ad_poll_wait(n ? watches : NULL, (nfds_t)n, ms);
    }
#else
    rc = ad_poll_wait(NULL, 0, ms);
#endif
#if AD_PROFILE
    /* The reactor counts its raw result before filtering inactive tags. */
#if AD_REACTOR
    if (!reactor)
#endif
        AD_COUNT(nonblocking_signals, ms == 0 && rc > 0);
#endif
    if (rc < 0) {
        if (AD_ERROR(rc) != EINTR)
            ad_fail(r, AD_IO, AD_ERROR(rc));
#if AD_PROFILE
        else
            AD_COUNT(nonblocking_interrupts, ms == 0);
#endif
        ad_profile_sample(r, ms, 0, 0);
        return 0;
    }
    if (!rc) {
        ad_profile_sample(r, ms, 0, 0);
#if AD_REACTOR
        return reactor && !r->error;
#else
        return 0;
#endif
    }
#if AD_HAS_WATCHES
    /* Invalidate every lost number before any other event can fail.
     * Cleanup must never close a number shown to have been lost.
     */
    for (i = 0; i < n; ++i) {
        if (!(watches[i].revents & POLLNVAL)) continue;
#if AD_HAS_MUX_IO
        ad_lost_fd(r, fdids[i]);
#else
        ad_lost_fd(r, r->tasks[ids[i]].io_id);
#endif
    }
    for (i = 0; i < n && r->error == AD_OK; ++i) {
        ad_task *t = &r->tasks[ids[i]];
#if AD_HAS_MUX_IO
        if (arms[i] >= 0) {
            if (ad_mux_parked(t) &&
                (watches[i].revents & (watches[i].events | POLLHUP | POLLERR))) {
                t->prefix |= UINT32_C(1) << arms[i];
#if AD_PROFILE
                active = progress = 1;
#endif
            }
            continue;
        }
#endif
#if AD_PROFILE
        /* Only parked transfers reach this point. Partial words advance
         * have without waking, while EOF can wake without moving a byte. */
        int have = t->have;
        if (watches[i].revents & (watches[i].events | POLLHUP | POLLERR)) active = 1;
#endif
#if AD_HAS_READ
        if (t->state == AD_READ && (watches[i].revents & (POLLIN | POLLHUP | POLLERR)))
            ad_read_progress(r, t);
#endif
#if AD_HAS_WRITE
        if (t->state == AD_WRITE && (watches[i].revents & (POLLOUT | POLLHUP | POLLERR)))
            ad_write_progress(r, t);
#endif
#if AD_PROFILE
        if (t->have != have || t->state == AD_READY) progress = 1;
#endif
    }
#else
    (void)n;
#endif
    ad_profile_sample(r, ms, active, progress);
    return 0;
}
#else
static void ad_poll(ad_run *r, uint64_t next, int immediate)
{ (void)r; (void)next; (void)immediate; }
#endif

#if AD_HAS_IO || AD_REPLAY || AD_BORROWED_INPUT
static int ad_overlap(uintptr_t a, size_t a_size, uintptr_t b, size_t b_size)
{
    return a <= b ? b - a < a_size : a - b < b_size;
}
#endif

#if AD_BORROWED_INPUT
/* The host supplies initialized, stable storage. Check both address
 * intervals before narrowing the length or touching either range. */
static int ad_borrow_valid(const uint8_t *input, uint64_t length, uintptr_t out, size_t size)
{
    if (length > INT_MAX || out > ~(uintptr_t)0 - size) return 0;
    if (!length) return 1;
    return input && (uintptr_t)input <= ~(uintptr_t)0 - length &&
           !ad_overlap((uintptr_t)input, (size_t)length, out, size);
}
#endif

#if AD_HAS_IO && !AD_REPLAY && AD_ADMISSION_FDS > 1
/* A later invalid slot must not mask an earlier watch error. On rejection
 * probe only the validated prefix, in the original per-slot order. */
static void ad_reject_prefix(ad_run *r, struct pollfd *watches, int count, int detail)
{
    for (int i = 0; i < count; ++i) {
        int rc;
        do {
            watches[i].revents = 0;
            AD_COUNT(admission_polls, 1);
            rc = ad_poll_wait(&watches[i], 1, 0);
        } while (rc < 0 && AD_ERROR(rc) == EINTR);
        if (rc < 0) {
            ad_fail(r, AD_IO, AD_ERROR(rc));
            return;
        }
        if (watches[i].revents & POLLNVAL) {
            ad_fail(r, AD_INVALID, EBADF);
            return;
        }
    }
    ad_fail(r, AD_INVALID, detail);
}
#endif

#if AD_IO_SPAN && AD_REACTOR
static int ad_io_turns(ad_run *r);
#endif

static void ad_execute(ad_run *r, int32_t *const *slots, int nslots)
{
    int i;
    ad_task *root = &r->tasks[0];
#if AD_REPLAY
    (void)slots;
    if (!ad_replay_admit(r, nslots)) return;
#elif AD_HAS_IO
    _Static_assert(AD_ADMISSION_FDS > 0 && AD_ADMISSION_FDS <= AD_MAX_FDS,
                   "invalid descriptor admission width");
    int32_t *checked_slots[AD_ADMISSION_FDS];
    struct pollfd watches[AD_ADMISSION_FDS];
    int j, detail = 0;
    /* No caller storage is retained. Validate the entire batch before
     * transferring any descriptor or writing any caller slot.
     */
    if ((nslots != 0 && nslots != AD_ADMISSION_FDS) ||
        (nslots > 0 && (!slots || (uintptr_t)slots % _Alignof(int32_t *) != 0)) ||
        (nslots == 0 && slots != NULL) ||
        (nslots > 0 && ad_overlap((uintptr_t)slots, (size_t)nslots * sizeof(*slots),
                                  (uintptr_t)r, sizeof(*r)))) {
        ad_fail(r, AD_INVALID, nslots);
        return;
    }
    for (i = 0; i < nslots; ++i) {
        int32_t *slot = slots[i];
        int fd, flags, mode, access;
        if (!slot || (uintptr_t)slot % _Alignof(int32_t) != 0 ||
            ad_overlap((uintptr_t)slot, sizeof(*slot), (uintptr_t)r, sizeof(*r)) ||
            ad_overlap((uintptr_t)slot, sizeof(*slot), (uintptr_t)slots,
                       (size_t)nslots * sizeof(*slots))) {
            detail = i;
            break;
        }
        fd = *slot;
        if (fd < 0) {
            detail = i;
            break;
        }
        for (j = 0; j < i; ++j) {
            if (ad_overlap((uintptr_t)slot, sizeof(*slot),
                           (uintptr_t)checked_slots[j], sizeof(*slot)) ||
                fd == watches[j].fd) break;
        }
        if (j < i) {
            detail = i;
            break;
        }
        do {
            flags = ad_sys_flags(fd);
        } while (flags < 0 && AD_ERROR(flags) == EINTR);
        if (flags < 0 || !(flags & O_NONBLOCK)) {
            detail = flags < 0 ? AD_ERROR(flags) : 0;
            break;
        }
        mode = flags & O_ACCMODE;
        access = ad_slot_access(i);
        /* O_PATH, O_EVTONLY and O_EXEC can appear as O_RDONLY in F_GETFL.
         * Require the access needed by the complete static use of the slot.
         */
        if (access < 1 || access > 3
#if defined(__linux__) && AD_NO_ALLOC
            || (flags & O_PATH)
#else
            || (flags & O_EVTONLY)
#ifdef O_EXEC
            || (flags & O_EXEC)
#endif
#endif
            || ((access & 1) && mode != O_RDONLY && mode != O_RDWR)
            || ((access & 2) && mode != O_WRONLY && mode != O_RDWR)) {
            break;
        }
        checked_slots[i] = slot;
        watches[i].fd = fd;
        watches[i].events = ((access & 1) ? POLLIN : 0) |
                            ((access & 2) ? POLLOUT : 0);
        watches[i].revents = 0;
    }
    if (i < nslots) {
#if AD_ADMISSION_FDS > 1
        ad_reject_prefix(r, watches, i, detail);
#else
        ad_fail(r, AD_INVALID, detail);
#endif
        return;
    }
    /* Only a complete batch uses the fast path. A failed or interrupted
     * poll gives no usable revents. Never transfer a partially checked set. */
    if (nslots) {
        for (;;) {
            AD_COUNT(admission_polls, 1);
            int rc = ad_poll_wait(watches, AD_ADMISSION_FDS, 0);
            if (rc >= 0) break;
            int error = AD_ERROR(rc);
            if (error != EINTR) {
                ad_fail(r, AD_IO, error);
                return;
            }
            for (j = 0; j < nslots; ++j) watches[j].revents = 0;
        }
        for (i = 0; i < nslots; ++i) {
            if (watches[i].revents & POLLNVAL) {
                ad_fail(r, AD_INVALID, EBADF);
                return;
            }
        }
    }
    for (i = 0; i < nslots; ++i) {
        r->fds[i] = watches[i].fd;
        r->owners[i] = 0;
        *checked_slots[i] = -1;
    }
    r->nfds = nslots;
#else
    if (slots || nslots) {
        ad_fail(r, AD_INVALID, nslots);
        return;
    }
#endif
    r->count = 1;
#if AD_HAS_SCOPE
    r->order[r->norder++] = 0;
    for (i = 1; i <= AD_MAX_SCOPES; ++i) r->scopes[i].owner = -1;
#endif
    root->io_id = -1;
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
            if (state != AD_DONE && state != AD_STOPPED && state != AD_FREE) {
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
        int urgent = 0;
#if AD_HAS_MUX
        /* Check local sources before deciding whether poll may sleep.
         * Include a zero-time readiness sample in the same arbitration. */
        for (i = 0; i < r->count; ++i) {
            ad_task *t = &r->tasks[i];
            if (!ad_mux_parked(t)) continue;
            t->prefix = 0;
            urgent |= ad_mux_scan(r, t, &next, 0);
        }
        if (r->error) break;
#endif
        int immediate = r->ready || urgent;
#if AD_HAS_WATCHES
        int watching = r->io_waiters != 0;
#else
        int watching = 0;
#endif
        if (!immediate && !next && !watching) {
            ad_fail(r, AD_DEADLOCK, 0);
            break;
        }
#if AD_IO_SPAN && AD_REACTOR
        if (watching && r->ready == 1) {
            /* Both outcomes have already sampled the original boundary. */
            if (ad_io_turns(r)) continue;
        } else
#endif
        if (watching || !immediate)
            ad_poll(r, next, immediate);
#if AD_HAS_MUX
        for (i = 0; i < r->count && !r->error; ++i) {
            ad_task *t = &r->tasks[i];
            if (ad_mux_parked(t)) (void)ad_mux_scan(r, t, &next, 1);
        }
#endif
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
#if AD_REPLAY
        if (!ad_replay_dispatch(r, id)) break;
#endif
        ad_task *current = &r->tasks[id];
        ad_profile_dispatch(r, current);
#if AD_LOCAL_STEPS
        ad_step(r, &current);
#else
        ad_step(r, current);
#endif
        if (current->state == AD_RUNNING)
            ad_wake(r, current);
    }
#if AD_REACTOR
    /* No more waits. Retire remaining filters with the queue as a unit. */
    r->reactor.reading = r->reactor.writing = 0;
#endif
    /* Includes parked, cancelled and completed tasks. Already-released slots
     * are -1, so a descriptor is closed at most once.
     */
    for (i = 0; i < r->count; ++i) {
        ad_task *t = &r->tasks[i];
#if AD_HAS_FAILURE
        ad_check_observed(r, i);
#endif
        if (t->state != AD_DONE)
            t->state = AD_STOPPED;
        t->deadline = 0;
        ad_drop_fd(r, t);
    }
#if AD_REACTOR
    /* Preserve task failure and user-descriptor cleanup precedence. */
    ad_reactor_close(r);
#endif
    r->ready = 0;
}
