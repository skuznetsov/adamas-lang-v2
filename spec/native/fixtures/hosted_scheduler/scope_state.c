/* Exercise the instant between reclamation and dispatch. A black-box
 * result can hide a stale entry if a new task finishes before its duplicate
 * gets a turn. */
#define AD_NO_ALLOC 1
#define AD_HAS_SCOPE 1
#define AD_HAS_FAILURE 1
#define AD_HAS_COMPLETIONS 1
#define AD_PRIVATE_AWAIT 1
#define AD_HAS_IO 0
#define AD_HAS_TIMER 0
#define AD_HAS_READ 0
#define AD_HAS_READ_BUFFER 1
#define AD_HAS_WRITE 0
#include "types.h"
#include "runtime.c"
#include "channels.c"
#include <assert.h>

static void ad_step(ad_run *r, ad_task *t)
{
    if (t != &r->tasks[0]) {
        ad_finish(r, t, 0);
        return;
    }

    r->head = AD_MAX_TASKS - 2;
    ad_spawn(r, t, 1, 0, 0);
    ad_scope_enter(r, t);
    ad_spawn(r, t, 1, 1, 0);
    int recycled = t->v[1];
    ad_task *old = &r->tasks[recycled];
    old->ticket = 18;
    old->rotation = 2;
    old->have = 1;
    old->message[5] = 7;
    old->result = 3;
    ad_spawn(r, t, 1, 2, 0);
    ad_scope_abort(r, t, 1);
    assert(r->ready == 1 && r->queue[r->head] == t->v[0]);
    assert(r->norder == 2 && old->state == AD_FREE);
    /* Reserve a previously occupied ID without touching its stale
       payload, making a frame copy, adding a member or enqueuing it. */
    old->failure_width = 1;
    ad_scope_enter(r, t);
    ad_hold_await(r, t);
    assert(r->held[recycled] == t->active && old->state == AD_FREE);
    assert(old->message[5] == 7 && old->failure_width == 1);
    assert(r->norder == 2 && r->ready == 1 && !r->scopes[t->active].live);
    assert(r->pending[0] == 1);
    uint64_t ticket = r->ticket;
    ad_finish_await(r, t);
    assert(r->ticket == ticket + 1 && !r->pending[0]);
    ad_spawn(r, t, 1, 3, 0);
    assert(t->v[3] == recycled + 1 && r->held[recycled] == t->active);
    ad_scope_abort(r, t, 1);
    assert(!r->held[recycled] && !r->error);
    ad_scope_enter(r, t);
    ad_spawn(r, t, 1, 3, 0);
    assert(t->v[3] == recycled && old->state == AD_READY);
    assert(r->ready == 2 && r->queue[(r->head + 1) % AD_MAX_TASKS] == recycled);
    assert(!old->ticket && !old->rotation && !old->have && !old->message[5] && !old->result);
    assert(old->io_id == -1 && old->selected == -1 && !old->failure_width);
    /* A cancellation stops every private descendant before slot reuse. */
    ad_scope_enter(r, old);
    ad_hold_await(r, old);
    ad_hold_await(r, old);
    ticket = r->ticket;
    ad_cancel(r, t, recycled);
    assert(r->ticket == ticket + 3 && !r->pending[recycled]);
    assert(!r->held[recycled + 1] && !r->held[recycled + 2]);
    ad_scope_abort(r, t, 1);
    assert(r->ready == 1 && r->queue[r->head] == t->v[0]);
    /* A typed reservation must clear stale observation metadata without
       enqueuing a child or making the scope wait for a phantom member. */
    old->observed = 1;
    old->failure_width = 1;
    old->v[5] = 123;
    ad_scope_enter(r, t);
    ad_hold_typed_await(r, t, 3);
    assert(t->v[3] == recycled && !old->observed && !old->failure_width);
    assert(old->state == AD_DONE && old->group == t->active && !old->parent);
    assert(old->v[5] == 123 && !r->scopes[t->active].live && r->ready == 1);
    assert(r->norder == 3 && r->order[2] == recycled && r->pending[0] == 1);
    ticket = r->ticket;
    ad_fail_await(r, t, recycled, (int32_t[]){3, 42}, 2);
    assert(r->ticket == ticket + 1 && !r->pending[0]);
    assert(old->failure_width == 2 && !old->observed);
    ad_observe_join(r, t, t->v[3], 3, 1, 2);
    assert(old->observed && t->v[3] == 1 && t->v[4] == 3 && t->v[5] == 42);
    ad_scope_leave(r, t);
    assert(!r->error && old->state == AD_FREE && r->norder == 2);
    ad_finish(r, t, 42);
}

/* A zero-filled stack would hide both missing initialization and
 * unnecessary clearing of unpublished capacity. */
static void dirty_run(ad_run *r, unsigned char pattern)
{
    memset(r, pattern, sizeof(*r));
    ad_init(r);
    assert(!r->count && !r->head && !r->ready && !r->norder && !r->nfds);
    assert(!r->nchan && !r->pool_used && !r->read_words && !r->ticket);
    assert(!r->error && !r->detail && !r->cleanup);
    for (int i = 0; i < AD_MAX_TASKS; ++i) assert(!r->held[i] && !r->pending[i]);
    for (int i = 0; i < AD_LOCALS; ++i) assert(!r->tasks[0].v[i]);
    assert(*(unsigned char *)&r->tasks[1] == pattern);
    assert(*(unsigned char *)&r->channels[0] == pattern);
    assert(*(unsigned char *)&r->queue[0] == pattern);
    for (size_t i = 0; i < sizeof(r->pool); ++i)
        assert(((unsigned char *)&r->pool)[i] == pattern);
}

static void first_use(ad_run *r)
{
    ad_task *root = r->tasks;
    r->count = 1;
    root->state = AD_RUNNING;
    root->active = 1;
    r->scopes[1].live = 0;
    ad_hold_await(r, root);
    ad_hold_typed_await(r, root, 0);
    assert(r->count == 3 && r->tasks[1].state == AD_FREE && r->tasks[2].state == AD_DONE);
    assert(!r->tasks[1].read_capacity && !r->tasks[2].read_capacity);
    root->v[AD_LOCALS - 1] = 42;
    ad_spawn(r, root, 1, 1, 0);
    ad_task *child = &r->tasks[3];
    assert(!r->error && r->count == 4 && child->v[AD_LOCALS - 1] == 42);
    assert(!child->failure_width && !child->observed && !child->read_capacity && !child->rotation);

    /* A partial FIFO and a five-byte buffer both move by whole words.
     * Their untouched tails must be initialized before the first move. */
    ad_channel_new(r, root, 1, 1, 1, 2);
    child->active = 2;
    ad_channel_new(r, child, 3, 1, 1, 2);
    ad_channel_push(r, &r->channels[1], (int32_t[]){17});
    assert(r->pool[1] == 17 && !r->pool[2] && !r->pool[3]);
    ad_release_channels(r, 1);
    assert(r->pool_used == 3 && r->pool[0] == 17 && !r->pool[1] && !r->pool[2]);
    ad_buffer_init(r, root, 4);
    ad_buffer_init(r, child, 5);
    assert(!r->error && r->read_words == 3);
    unsigned char *bytes = (unsigned char *)&r->pool;
    bytes[4 * child->read_base] = 31;
    child->read_count = 1;
    for (int i = 1; i < 8; ++i) assert(!bytes[4 * child->read_base + i]);
    ad_slice_make(r, child, 0, child->read_count, 0, 1, 0, 6);
    assert(!r->error && !child->v[6] && child->v[7] == 1);
    int previous = child->read_base;
    ad_buffer_release(r, root);
    assert(child->read_base == AD_POOL_WORDS - 2 && r->read_words == 2);
    /* Leave the stale address readable but wrong. A copied payload
     * would also miss the change to the actual live byte. */
    assert(previous != child->read_base);
    bytes[4 * previous] = 71;
    bytes[4 * child->read_base] = 42;
    ad_slice_get(r, child, child->v[6], child->v[7], 0, 8);
    assert(!r->error && child->v[8] == 42);
    bytes[4 * child->read_base] = 31;
    ad_buffer_get(r, child, 0, 4);
    assert(!r->error && child->v[4] == 31);
    assert(!r->pool[AD_POOL_WORDS - 1]);
    ad_buffer_get(r, child, 1, 4);
    assert(r->error == AD_INVALID && r->detail == 1);
}

static void slice_bounds(ad_run *r)
{
    ad_task *t = r->tasks;
    ad_buffer_init(r, t, 16);
    ad_slice_make(r, t, 0, 0, 0, 1, 0, 0);
    assert(r->error == AD_INVALID && r->detail == 1);
    r->error = 0;
    t->read_count = 4;
    ad_slice_make(r, t, 0, 4, 2, 0, 0, 0);
    assert(!r->error && t->v[0] == 2 && !t->v[1]);
    t->v[2] = 57;
    ad_slice_get(r, t, t->v[0], t->v[1], 0, 2);
    assert(r->error == AD_INVALID && !r->detail && t->v[2] == 57);
    r->error = 0;
    ad_slice_make(r, t, 1, 3, 1, INT32_MAX, 0, 0);
    assert(r->error == AD_INVALID && r->detail == INT32_MAX);
    r->error = 0;
    ad_slice_get(r, t, INT32_MAX, 2, 1, 2);
    assert(r->error == AD_INVALID && r->detail == 1 && t->v[2] == 57);
}

/* A suspended send may leave arbitrary words beyond a result. Inspect
 * both asymmetric layouts and the adjacent word in a dirty frame. */
static void result_snapshots(ad_run *r)
{
    ad_task *owner = &r->tasks[0], *child = &r->tasks[1];
    r->count = 2;
    child->state = AD_DONE;
    child->failure_width = 0;
    child->message[0] = 11;
    child->message[1] = 42;
    child->message[2] = 123;
    int32_t *row = &owner->v[AD_LOCALS - 5];
    row[4] = 456;
    ad_settlement_row(child, row, 2, 3);
    assert(!row[0] && row[1] == 11 && row[2] == 42 && !row[3] && row[4] == 456);
    row[2] = row[3] = 123;
    child->failure_width = 1;
    child->observed = 0;
    ad_join(r, owner, 1, AD_LOCALS - 4, 3, -1);
    assert(!r->error && !child->observed);
    ad_observe_join(r, owner, 1, AD_LOCALS - 5, 3, 1);
    assert(child->observed && row[0] == 1 && row[1] == 11 && !row[2] && !row[3] && row[4] == 456);
    child->state = AD_STOPPED;
    child->failure_width = 0;
    ad_settlement_row(child, row, 3, 0);
    assert(row[0] == 1 && !row[1] && !row[2] && !row[3] && row[4] == 456);
    ad_settlement_row(child, row, 3, 1);
    assert(row[0] == 2 && !row[1] && !row[2] && !row[3] && row[4] == 456);
    ad_join(r, owner, 1, AD_LOCALS - 1, 2, -1);
    assert(r->error == AD_INVALID && row[4] == 456);
}

int main(void)
{
    ad_run r;
    dirty_run(&r, 0x3c);
    result_snapshots(&r);
    dirty_run(&r, 0x8b);
    slice_bounds(&r);
    dirty_run(&r, 0xa5);
    first_use(&r);
    dirty_run(&r, 0xff);
    ad_execute(&r, NULL, 1);
    assert(r.error == AD_INVALID && !r.count && !r.cleanup && !r.tasks[0].result);
    dirty_run(&r, 0x5a);
    ad_execute(&r, NULL, 0);
    assert(!r.error && r.tasks[0].result == 42 && r.tasks[1].state == AD_DONE);

    /* Exhaustion on an invisible completion still reports LIMIT and
       cannot leave the cancelled owner's private IDs reserved. */
    ad_task *root = &r.tasks[0];
    ad_scope_enter(&r, root);
    ad_spawn(&r, root, 1, 0, 0);
    int id = root->v[0];
    ad_scope_enter(&r, &r.tasks[id]);
    ad_hold_await(&r, &r.tasks[id]);
    ad_hold_await(&r, &r.tasks[id]);
    r.ticket = UINT64_MAX - 1;
    ad_cancel(&r, root, id);
    assert(r.error == AD_LIMIT && r.ticket == UINT64_MAX);
    assert(r.tasks[id].state == AD_STOPPED && !r.pending[id]);
    for (int i = 1; i < r.count; ++i) assert(!r.held[i]);
    return 0;
}
