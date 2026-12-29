/* Inject reordered and stale kernel batches at the real scheduler boundary.
 * This probe deliberately uses mock host calls. Separate exported clients
 * exercise the private syscall wrappers and the machine-code verifier. */
#define AD_NO_ALLOC 0
#define AD_HAS_IO 1
#define AD_HAS_READ 1
#define AD_HAS_MUX_IO 0
#define AD_HAS_WRITE 1
#define AD_ADMISSION_FDS 4
#include "types.h"
#include "kernel.h"
#include <assert.h>

static int opened, closed, released, changes, changes_error, fail_at, wait_error, close_error;
static int queue = 90, open_error, returned, attempts, expected_ms;
static struct kevent64_s batch[8];
static int mock_create(void)
{
    ++opened;
    if (open_error) { errno = open_error; return -1; }
    return queue;
}
static int mock_close(int fd)
{
    if (fd == queue) {
        ++closed;
        if (close_error) { errno = close_error; return -1; }
    } else {
        assert(fd >= 10 && fd <= 13);
        ++released;
    }
    return 0;
}
static ssize_t mock_read(int fd, void *buffer, size_t length)
{
    assert(length == 1 && fd >= 10 && fd <= 13);
    ++attempts;
    *(unsigned char *)buffer = (unsigned char)fd;
    return 1;
}
static int mock_event(int fd, const struct kevent64_s *change, int n, struct kevent64_s *out,
                      int capacity, unsigned flags, const struct timespec *timeout)
{
    assert(fd == queue);
    if (n) {
        assert(change && n == 1 && !out && !capacity && !flags && !timeout);
        assert(!change->ext[0] && !change->ext[1] && !change->fflags && !change->data);
        assert(change->flags == (EV_ADD | EV_ENABLE) || change->flags == EV_DELETE);
        if (++changes == fail_at) { errno = changes_error; return -1; }
        return 0;
    }
    assert(!change && out && capacity == 4);
    assert(flags == (expected_ms == 0 ? KEVENT_FLAG_IMMEDIATE : 0u));
    if (expected_ms > 0) {
        assert(timeout && timeout->tv_sec == expected_ms / 1000);
        assert(timeout->tv_nsec == (expected_ms % 1000) * 1000000L);
    } else {
        assert(!timeout);
    }
    if (wait_error) { errno = wait_error; return -1; }
    if (returned <= capacity) memcpy(out, batch, (size_t)returned * sizeof(*out));
    return returned;
}

#define kqueue mock_create
#define kevent64(...) mock_event(__VA_ARGS__)
#define close mock_close
#define read mock_read
#include "runtime.c"
#include "channels.c"

static int ad_slot_access(int index) { (void)index; return 1; }
static void ad_step(ad_run *r, ad_task *t) { (void)r; (void)t; }

static void setup(ad_run *r)
{
    memset(r, 0xa5, sizeof(*r));
    ad_init(r);
    r->count = r->nfds = 2;
    for (int i = 0; i < 2; ++i) {
        ad_task *t = &r->tasks[i];
        memset(t, 0, sizeof(*t));
        t->state = AD_READ;
        t->io_id = 1 - i;
        t->width = 1;
        r->fds[i] = 10 + i;
        r->owners[i] = 1 - i;
        ad_watch_io(r, t);
    }
    opened = closed = released = changes = changes_error = fail_at = 0;
    wait_error = close_error = open_error = returned = attempts = expected_ms = 0;
}
static void event(ad_run *r, int id, int filter, int error)
{
    struct kevent64_s *e = &batch[returned++];
    EV_SET64(e, r->fds[id], filter, error ? EV_ERROR : EV_EOF, 0, error,
             r->reactor.tags[id], 0, 0);
}

int main(void)
{
    ad_run r;
    setup(&r);
    ad_poll(&r, 0, 1);
    assert(opened == 1 && changes == 2 && !r.ready);
    event(&r, 0, EVFILT_READ, 0);
    event(&r, 0, EVFILT_READ, 0);
    event(&r, 1, EVFILT_READ, 0);
    ad_poll(&r, 0, 1);
    assert(!r.error && r.ready == 2 && r.queue[0] == 0 && r.queue[1] == 1);
    assert(attempts == 2 && r.tasks[0].v[0] == 11 && r.tasks[1].v[0] == 10);
    assert(!r.io_waiters && changes == 2 && opened == 1);

    setup(&r);
    ad_poll(&r, 0, 1);
    event(&r, 0, EVFILT_READ, 0);
    ad_cancel(&r, r.tasks, 1);
    assert(changes == 3 && released == 1 && r.reactor.reading == 2 && r.io_waiters == 1);
    ad_cancel(&r, r.tasks, 1);
    assert(released == 1);
    /* Reuse the number and logical index, a stronger test than the ABI
     * requires. The old tag cannot wake the replacement. */
    r.fds[0] = 10;
    r.owners[0] = 1;
    r.tasks[1].state = AD_READ;
    r.tasks[1].io_id = 0;
    ad_watch_io(&r, r.tasks + 1);
    ad_poll(&r, 0, 1);
    assert(!r.error && !r.ready && !attempts && changes == 4);
    event(&r, 0, EVFILT_READ, 0);
    ad_poll(&r, 0, 1);
    assert(!r.error && attempts == 1 && r.ready == 1 && r.queue[0] == 1);
    assert(ad_reactor_prepare(&r, 2, 0, 1) == 1 && r.reactor.reading == 3);
    assert(ad_reactor_prepare(&r, 2, 0, 0) == 1 && r.reactor.reading == 2);

    setup(&r);
    assert(ad_reactor_prepare(&r, 1, 1, 0) == 1 && changes == 2);
    struct pollfd watches[] = {{10, POLLOUT, 0}, {10, POLLIN, 0}};
    int ids[] = {0, 0};
    event(&r, 0, EVFILT_READ, 0);
    assert(ad_reactor_wait(&r, watches, ids, 2, 0) == 1);
    assert(watches[0].revents == 0 && watches[1].revents == POLLIN);
    assert(ad_reactor_prepare(&r, 0, 1, 0) == 1 && changes == 4);
    event(&r, 0, EVFILT_WRITE, 0);
    watches[1].revents = 0;
    expected_ms = 1234;
    assert(ad_reactor_wait(&r, watches, ids, 2, expected_ms) == 2);
    assert(watches[0].revents == POLLOUT && !watches[1].revents);
    watches[0].revents = 0;
    expected_ms = -1;
    assert(ad_reactor_wait(&r, watches, ids, 2, -1) == 2);
    assert(watches[0].revents == POLLOUT && !watches[1].revents);
    /* A move also retires the old owner's tag. */
    ad_spawn(&r, r.tasks + 1, 1, 0, 1);
    assert(!r.error && !r.reactor.writing && r.owners[0] == 2 && changes == 5);

    setup(&r);
    fail_at = 2;
    changes_error = EINTR;
    ad_poll(&r, 0, 1);
    assert(!r.error && closed == 1 && r.reactor.fd < 0 && !r.reactor.reading);
    wait_error = EINTR;
    ad_poll(&r, 0, 1);
    assert(!r.error && opened == 2 && changes == 4 && !r.ready);
    wait_error = EIO;
    ad_poll(&r, 0, 1);
    assert(r.error == AD_IO && r.detail == EIO && opened == 2);
    close_error = EINTR;
    ad_reactor_close(&r);
    ad_reactor_close(&r);
    assert(closed == 2 && r.error == AD_IO && r.detail == EIO && r.cleanup == EINTR);

    setup(&r);
    fail_at = 2;
    changes_error = ENOTSUP;
    assert(ad_reactor_prepare(&r, 3, 0, 0) == 0);
    assert(ad_reactor_prepare(&r, 3, 0, 0) == 0);
    assert(!r.error && opened == 1 && closed == 1 && !r.reactor.reading);
    setup(&r);
    open_error = EMFILE;
    ad_poll(&r, 0, 1);
    assert(r.error == AD_IO && r.detail == EMFILE && !changes && !closed);
    setup(&r);
    fail_at = 1;
    changes_error = EBADF;
    ad_poll(&r, 0, 1);
    assert(r.error == AD_LOST && r.fds[0] == -1 && r.owners[0] == -1 && closed == 1);
    ad_drop_fd(&r, r.tasks + 1);
    assert(!released);

    setup(&r);
    ad_poll(&r, 0, 1);
    event(&r, 0, EVFILT_READ, EIO);
    event(&r, 1, EVFILT_READ, ENOMEM);
    ad_poll(&r, 0, 1);
    assert(r.error == AD_IO && r.detail == ENOMEM && !attempts);
    setup(&r);
    ad_poll(&r, 0, 1);
    event(&r, 0, EVFILT_READ, EIO);
    event(&r, 1, EVFILT_READ, EBADF);
    event(&r, 0, EVFILT_READ, EBADF);
    ad_poll(&r, 0, 1);
    assert(r.error == AD_LOST && r.detail == EBADF && r.fds[0] == -1 && r.fds[1] == -1);
    setup(&r);
    queue = 10;
    ad_poll(&r, 0, 1);
    ad_reactor_close(&r);
    assert(r.error == AD_LOST && closed == 1 && !released && !changes);
    queue = 90;
    setup(&r);
    returned = 5;
    ad_poll(&r, 0, 1);
    assert(r.error == AD_IO && r.detail == EIO && !attempts);
    setup(&r);
    r.reactor.serial = UINT64_MAX >> 6;
    ad_poll(&r, 0, 1);
    assert(r.error == AD_LIMIT && !changes);
    return 0;
}
