/* Controlled host samples for the single-head I/O turn path. The scheduler
 * and reactor are real; only kernel calls and the private span are injected. */
#define _DARWIN_C_SOURCE
#define AD_NO_ALLOC 1
#define AD_IO_SPAN 1
#define AD_LOCAL_STEPS 1
#define AD_HAS_IO 1
#define AD_HAS_READ 1
#define AD_HAS_WRITE 0
#define AD_HAS_MUX_IO 0
#define AD_ADMISSION_FDS 2
#include "types.h"
#include "kernel.h"
#include <assert.h>
#include <errno.h>
#include <string.h>

#if AD_PROFILE
static struct AD_METRICS counters;
#endif

static int opened, closed, changes, waits, reads, expect_blocking;
static int wait_result, event_count, read_result[AD_ADMISSION_FDS];
static struct kevent events[4];

static int mock_create(void)
{
    ++opened;
    return 90;
}

static int mock_close(int fd)
{
    assert(fd == 90);
    ++closed;
    return 0;
}

static int mock_flags(int fd)
{
    assert(fd >= 10 && fd < 10 + AD_ADMISSION_FDS);
    return O_NONBLOCK | O_RDONLY;
}

static ssize_t mock_read(int fd, void *buffer, size_t length)
{
    int id = fd - 10;
    assert(id >= 0 && id < AD_ADMISSION_FDS && length > 0);
    ++reads;
    ssize_t result = read_result[id];
    if (result > 0) {
        assert((size_t)result <= length);
        memset(buffer, 0x5a, (size_t)result);
    }
    return result;
}

static int mock_event(int fd, const struct kevent *change, int n,
                      struct kevent *out, int capacity,
                      const struct timespec *timeout)
{
    assert(fd == 90);
    if (n) {
        assert(change && n == 1 && !out && !capacity && !timeout);
        ++changes;
        return 0;
    }
    assert(!change && out && capacity >= 2);
    assert((timeout == NULL) == expect_blocking);
    if (timeout) assert(timeout->tv_sec == 0 && timeout->tv_nsec == 0);
    ++waits;
    if (wait_result) return wait_result;
    assert(event_count <= capacity);
    memcpy(out, events, (size_t)event_count * sizeof(*out));
    return event_count;
}

static int mock_poll(struct pollfd *fds, nfds_t count, int ms)
{
    (void)fds;
    (void)count;
    (void)ms;
    return 0;
}

/* Route the real reactor through the controlled host above. */
#define ad_sys_kqueue mock_create
#define ad_sys_kevent mock_event
#define ad_sys_close mock_close
#define ad_sys_flags mock_flags
#define ad_sys_read mock_read
#undef ad_poll_wait
#define ad_poll_wait mock_poll
#include "runtime.c"
#include "channels.c"

#define AD_CHECKPOINT_FIRST 0
#define AD_CHECKPOINT_WORDS AD_LOCALS
#include <quantum.c>

static int span_calls, span_end, span_fail_after, span_blocked;
static int span_failure_detail;

static int ad_may_span(const ad_task *t)
{
    return !span_blocked && t->pc < span_end;
}

static int ad_span(ad_run *r, ad_lane *lane, int limit)
{
    ad_task *t = lane->task;
    int steps = 0;
    ++span_calls;
    while (steps < limit && t->pc < span_end) {
#if AD_PROFILE
        lane->trace[steps] = 0;
#endif
        ++t->pc;
        ++t->v[0];
        --t->v[AD_LOCALS - 1];
        ++steps;
        if (span_fail_after && steps == span_fail_after) {
            t->v[7] = 0x1234;
            ad_fail(r, AD_OVERFLOW, span_failure_detail);
            break;
        }
    }
    return steps;
}

static void ad_step(ad_run *r, ad_task **current)
{
    (void)r;
    (void)current;
}

static int ad_slot_access(int index)
{
    (void)index;
    return 1;
}

static void reset_host(void)
{
    opened = closed = changes = waits = reads = 0;
    wait_result = event_count = expect_blocking = 0;
    for (int i = 0; i < AD_ADMISSION_FDS; ++i) read_result[i] = 1;
    memset(events, 0, sizeof(events));
    span_calls = span_fail_after = span_blocked = 0;
    span_failure_detail = 71;
}

static uint64_t tag_for(int id)
{
    return (UINT64_C(1) << 6) | (unsigned)id;
}

static void add_event(int index, int id, uint64_t tag, int flags, int error)
{
    EV_SET(&events[index], 10 + id, EVFILT_READ, (short)flags, 0, error,
           (void *)(uintptr_t)tag);
}

static void setup(ad_run *r, int active_waiters, int dormant)
{
    reset_host();
    memset(r, 0, sizeof(*r));
#if AD_PROFILE
    memset(&counters, 0, sizeof(counters));
    r->metrics = &counters;
#endif
    r->count = 1 + active_waiters;
    r->nfds = active_waiters + dormant;
    r->head = AD_MAX_TASKS - 1;
    r->ready = 1;
    r->queue[r->head] = 0;
    r->tasks[0].state = AD_READY;
    r->tasks[0].pc = 20;
    r->tasks[0].v[0] = 100;
    r->tasks[0].v[AD_LOCALS - 1] = 700;
    span_end = 100;
    for (int id = 0; id < r->nfds; ++id) {
        r->fds[id] = 10 + id;
        r->owners[id] = id < active_waiters ? id + 1 : 0;
        r->reactor.tags[id] = tag_for(id);
    }
    for (int i = 0; i < active_waiters; ++i) {
        ad_task *t = &r->tasks[i + 1];
        t->state = AD_READ;
        t->io_id = i;
        t->width = 1;
        t->dst = 3;
        r->io_waiters |= UINT64_C(1) << (i + 1);
    }
    r->reactor.fd = 90;
    r->reactor.serial = 1;
    r->reactor.reading = ((UINT64_C(1) << active_waiters) - 1) |
                         (((UINT64_C(1) << dormant) - 1) << active_waiters);
}

static void expect_frame(ad_task *t, int pc, const int32_t *v)
{
    assert(t->pc == pc && !memcmp(t->v, v, sizeof(t->v)));
}

static void commits_only_after_empty_or_dormant_sample(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];
    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    assert(ad_io_turns(&r) == 1);
    assert(waits == 1 && reads == 0 && span_calls == 1);
    assert(r.tasks[0].pc == 36 && r.tasks[0].v[0] == before[0] + 16 &&
           r.tasks[0].v[AD_LOCALS - 1] == before[AD_LOCALS - 1] - 16);
    assert(r.head == AD_MAX_TASKS - 1 && r.ready == 1 && r.queue[r.head] == 0);
    assert(r.tasks[1].state == AD_READ && r.io_waiters == (UINT64_C(1) << 1));

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    span_end = r.tasks[0].pc + 2;
    assert(ad_io_turns(&r) == 1);
    assert(waits == 1 && span_calls == 1 && r.tasks[0].pc == 22 &&
           r.tasks[0].v[0] == before[0] + 2 &&
           r.tasks[0].v[AD_LOCALS - 1] == before[AD_LOCALS - 1] - 2);
    assert(r.head == AD_MAX_TASKS - 1 && r.ready == 1 && r.queue[r.head] == 0);

    setup(&r, 1, 1);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 1;
    add_event(0, 1, tag_for(1), EV_EOF, 0);
    assert(ad_io_turns(&r) == 1);
    assert(waits == 1 && reads == 0 && r.tasks[0].pc == 36 &&
           r.tasks[0].v[0] == before[0] + 16 &&
           r.tasks[0].v[AD_LOCALS - 1] == before[AD_LOCALS - 1] - 16);
    assert(r.head == AD_MAX_TASKS - 1 && r.ready == 1 && r.queue[r.head] == 0);
    assert(r.tasks[1].state == AD_READ && r.io_waiters == (UINT64_C(1) << 1));
}

/* The sample that certifies the private prefix precedes its commit.
 * An EOF at the next boundary must win over a pending cancellation. */
static void samples_again_before_a_visible_exit(void)
{
    ad_run r;
    setup(&r, 1, 0);
    r.tasks[1].width = 2;
    r.tasks[1].have = 1;
    r.tasks[1].prefix = 0x5a;
    span_end = r.tasks[0].pc + 16;
    assert(ad_io_turns(&r) == 1);
    assert(waits == 1 && !reads && !ad_may_span(&r.tasks[0]));

    event_count = 1;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    read_result[0] = 0;
    assert(ad_io_turns(&r) == 0);
    assert(waits == 2 && reads == 1 && span_calls == 1);
    assert(r.error == AD_SHORT && r.detail == 1 && r.tasks[0].pc == span_end);
}

static void rolls_back_on_readiness_and_preserves_fifo_effects(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];
    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 1;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 1 && r.error == AD_OK);
    assert(r.head == AD_MAX_TASKS - 1 && r.ready == 2 &&
           r.queue[r.head] == 0 && r.queue[0] == 1);
    assert(r.tasks[0].state == AD_READY && r.tasks[1].state == AD_READY &&
           !r.io_waiters && r.tasks[1].v[3] == 0x5a);
    /* The caller's next pop must still choose the original head. */
    assert(r.tasks[r.queue[r.head]].state == AD_READY && r.queue[r.head] == 0);
}

static void rejects_partial_interrupt_and_error_samples(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];

    setup(&r, 1, 0);
    r.tasks[1].width = 2;
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 1;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 1 && r.tasks[1].state == AD_READ &&
           r.tasks[1].have == 1 && r.tasks[1].prefix == 0x5a &&
           r.io_waiters == (UINT64_C(1) << 1));

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    read_result[0] = -EAGAIN;
    event_count = 1;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 1 && r.tasks[1].state == AD_READ &&
           r.io_waiters == (UINT64_C(1) << 1) && r.ready == 1);

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    wait_result = -EINTR;
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 0 && r.error == AD_OK);

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    wait_result = -EIO;
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 0 && r.error == AD_IO && r.detail == EIO);

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 1;
    add_event(0, 0, tag_for(0), EV_ERROR, EIO);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 0 && r.error == AD_IO && r.detail == EIO);
}

static void rejects_stale_and_mixed_samples(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];

    setup(&r, 1, 1);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 1;
    add_event(0, 0, tag_for(0) + 64, EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 0 && r.error == AD_OK);

    setup(&r, 1, 1);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 1;
    add_event(0, 7, tag_for(7), EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 0 && r.error == AD_OK);

    setup(&r, 1, 1);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 2;
    add_event(0, 1, tag_for(1), EV_EOF, 0);
    add_event(1, 0, tag_for(0) + 64, EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 0 && r.error == AD_OK);

    setup(&r, 1, 1);
    memcpy(before, r.tasks[0].v, sizeof(before));
    event_count = 2;
    add_event(0, 1, tag_for(1), EV_EOF, 0);
    add_event(1, 0, tag_for(0), EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(waits == 1 && reads == 1 && r.ready == 2 && r.queue[r.head] == 0 &&
           r.queue[0] == 1 && r.tasks[1].state == AD_READY);
}

static void restores_checked_failure_before_ordinary_poll(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    span_fail_after = 3;
    span_failure_detail = 77;
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(span_calls == 1 && waits == 1 && reads == 0 && r.error == AD_OK && r.detail == 0);

    /* A speculative overflow must not mask the normal read error. The first
     * waiter wakes into the FIFO before the later waiter reports EIO. */
    setup(&r, 2, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    span_fail_after = 2;
    read_result[1] = -EIO;
    event_count = 2;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    add_event(1, 1, tag_for(1), EV_EOF, 0);
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(span_calls == 1 && waits == 1 && reads == 2);
    assert(r.error == AD_IO && r.detail == EIO);
    assert(r.head == AD_MAX_TASKS - 1 && r.ready == 2 &&
           r.queue[r.head] == 0 && r.queue[0] == 1);
    assert(r.tasks[1].state == AD_READY && r.tasks[2].state == AD_READ);
}

static void falls_back_for_short_or_blocked_head(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    span_end = r.tasks[0].pc + 1;
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(span_calls == 1 && waits == 1);

    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    span_blocked = 1;
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(span_calls == 0 && waits == 1);
}

static void requires_an_existing_reactor_for_a_private_commit(void)
{
    ad_run r;
    int32_t before[AD_LOCALS];
    setup(&r, 1, 0);
    memcpy(before, r.tasks[0].v, sizeof(before));
    r.reactor.fd = -1;
    r.reactor.reading = 0;
    assert(ad_io_turns(&r) == 0);
    expect_frame(&r.tasks[0], 20, before);
    assert(span_calls == 0 && opened == 1 && changes == 1 && waits == 1);
}

#if AD_PROFILE
/* Each assertion classifies a whole kernel observation, even if the
 * scheduler processes several descriptors or reports an error partway. */
static void checks_sample_accounting(void)
{
    ad_run r;
    const struct AD_METRICS *m = &counters;
    setup(&r, 1, 1);
    event_count = 1;
    add_event(0, 1, tag_for(1), EV_EOF, 0);
    assert(ad_io_turns(&r) == 1);
    assert(m->nonblocking_signals == 1 && m->nonblocking_dormant == 1);
    assert(!m->nonblocking_active && !m->nonblocking_useful && !m->nonblocking_progress);
    assert(m->nonblocking_validations == 1 && m->nonblocking_commits == 1 &&
           m->nonblocking_committed_steps == 16 && m->nonblocking_slots == 2);
    add_event(0, 0, tag_for(0) + 64, EV_EOF, 0);
    assert(!ad_io_turns(&r));
    assert(m->nonblocking_signals == 2 && m->nonblocking_dormant == 1 &&
           m->nonblocking_validations == 2 && m->nonblocking_commits == 1);
    add_event(0, 0, tag_for(0), 0, 0);
    read_result[0] = -EAGAIN;
    assert(!ad_io_turns(&r));
    assert(m->nonblocking_active == 1 && !m->nonblocking_progress && !m->nonblocking_useful);
    r.tasks[1].width = 2;
    read_result[0] = 1;
    assert(!ad_io_turns(&r));
    assert(m->nonblocking_progress == 1 && m->nonblocking_useful == 1 &&
           m->nonblocking_validation_useful == 1 && r.ready == 1);
    span_blocked = 1;
    read_result[0] = 0;
    assert(!ad_io_turns(&r));
    assert(r.error == AD_SHORT && r.detail == 1 && m->nonblocking_active == 3 &&
           m->nonblocking_errors == 1 && m->nonblocking_progress == 1 &&
           m->nonblocking_useful == 2 && m->nonblocking_validation_useful == 1);

    setup(&r, 2, 0);
    event_count = 2;
    add_event(0, 1, tag_for(1), 0, 0);
    add_event(1, 0, tag_for(0), 0, 0);
    read_result[1] = -EIO;
    assert(!ad_io_turns(&r));
    assert(reads == 2 && r.error == AD_IO && r.ready == 2);
    assert(m->nonblocking_signals == 1 && m->reactor_events == 2 &&
           m->nonblocking_active == 1 && m->nonblocking_errors == 1 &&
           m->nonblocking_progress == 1 && m->nonblocking_useful == 1 &&
           m->nonblocking_validation_useful == 1 && m->nonblocking_slots == 3);

    setup(&r, 1, 0);
    wait_result = -EINTR;
    assert(!ad_io_turns(&r));
    assert(m->nonblocking_interrupts == 1 && !m->nonblocking_useful);
    wait_result = -EIO;
    assert(!ad_io_turns(&r));
    assert(!m->nonblocking_signals && m->nonblocking_errors == 1 &&
           m->nonblocking_useful == 1 && m->nonblocking_validation_useful == 1);

    setup(&r, 1, 0);
    event_count = 1;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    read_result[0] = 0;
    r.ready = 0;
    expect_blocking = 1;
    assert(!ad_poll(&r, 0, 0));
    assert(m->blocking_polls == 1 && m->poll_slots == 2 && r.ready == 1 &&
           !m->nonblocking_slots && !m->nonblocking_signals &&
           !m->nonblocking_active && !m->nonblocking_useful);

    setup(&r, 1, 0);
    event_count = 1;
    add_event(0, 0, tag_for(0), EV_EOF, 0);
    read_result[0] = 0;
    counters.nonblocking_useful = UINT64_MAX;
    assert(!ad_io_turns(&r));
    assert(m->saturated && m->nonblocking_useful == UINT64_MAX &&
           m->nonblocking_progress == 1 && r.ready == 2);
}
#endif

int main(void)
{
#if AD_PROFILE
    checks_sample_accounting();
#endif
    samples_again_before_a_visible_exit();
    commits_only_after_empty_or_dormant_sample();
    rolls_back_on_readiness_and_preserves_fifo_effects();
    rejects_partial_interrupt_and_error_samples();
    rejects_stale_and_mixed_samples();
    restores_checked_failure_before_ordinary_poll();
    falls_back_for_short_or_blocked_head();
    requires_an_existing_reactor_for_a_private_commit();
    return 0;
}
