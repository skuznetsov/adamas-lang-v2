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
    ad_observe_join(r, t, t->v[3], 3, 2);
    assert(old->observed && t->v[3] == 1 && t->v[4] == 3 && t->v[5] == 42);
    ad_scope_leave(r, t);
    assert(!r->error && old->state == AD_FREE && r->norder == 2);
    ad_finish(r, t, 42);
}

int main(void)
{
    ad_run r;
    ad_zero(&r, sizeof(r));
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
