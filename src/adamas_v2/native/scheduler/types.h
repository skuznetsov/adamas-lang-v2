/* Compiler-private C11 runtime. Views carry indices within one run. */
#if AD_FREESTANDING
#if !AD_NO_ALLOC || AD_REPLAY || AD_PROFILE || AD_HAS_IO || AD_HAS_TIMER || AD_HAS_READ || AD_HAS_WRITE || AD_HAS_MUX_IO
#error "freestanding exports cannot use the host runtime"
#endif
#include <stdint.h>
typedef __SIZE_TYPE__ size_t;
#define NULL ((void *)0)
#define INT_MAX __INT_MAX__
#elif defined(__linux__) && AD_NO_ALLOC
/* Linux 64-bit UAPI layout. No system headers are needed except stdint.h. */
#include <stdint.h>
typedef __SIZE_TYPE__ size_t;
typedef __PTRDIFF_TYPE__ ssize_t;
typedef unsigned long nfds_t;
struct pollfd { int fd; short events, revents; };
struct timespec { long tv_sec, tv_nsec; };
#define NULL ((void *)0)
#define INT_MAX __INT_MAX__
#define EINTR 4
#define EIO 5
#define EBADF 9
#define EAGAIN 11
#define EWOULDBLOCK EAGAIN
#define O_ACCMODE 3
#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR 2
#define O_NONBLOCK (1 << 11)
#define O_PATH (1 << 21)
#define F_GETFL 3
#define CLOCK_BOOTTIME 7
#define POLLIN 0x001
#define POLLOUT 0x004
#define POLLERR 0x008
#define POLLHUP 0x010
#define POLLNVAL 0x020
#else
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#endif

#if AD_PROFILE
#include "scalar_export.h"
#endif

#ifndef AD_HAS_OWNED_BUFFER
#define AD_HAS_OWNED_BUFFER 0
#endif
#if AD_HAS_OWNED_BUFFER
#ifndef AD_OWNER_SLOTS
#define AD_OWNER_SLOTS 1
#endif
#if AD_OWNER_SLOTS < 1 || AD_OWNER_SLOTS > 64
#error "owned buffer slot count must be between 1 and 64"
#endif
#if AD_NO_ALLOC || !defined(__APPLE__)
#error "owned buffers require an allocating standalone Darwin program"
#endif
#include <stdlib.h>
#if AD_OWNER_SLOTS > 1
typedef struct {
    uint8_t *buffer;
    int read_capacity, read_count, read_limit;
} ad_owned_saved;
#endif
#endif

#define AD_HAS_WATCHES (AD_HAS_READ || AD_HAS_WRITE || AD_HAS_MUX_IO)

/* Standalone runtime probes and open programs keep the original layout. */
#ifndef AD_RUN_TASKS
#define AD_RUN_TASKS 64
#define AD_RUN_SCOPES 64
#define AD_RUN_CHANNELS 64
#define AD_RUN_POOL 4096
#define AD_RUN_FDS 64
#define AD_RUN_LOCALS 64
#endif
enum { AD_MAX_TASKS = AD_RUN_TASKS, AD_MAX_SCOPES = AD_RUN_SCOPES,
       AD_MAX_CHANNELS = AD_RUN_CHANNELS, AD_MAX_FDS = AD_RUN_FDS, AD_CAPACITY = 64,
       AD_LOCALS = AD_RUN_LOCALS, AD_ARMS = 8, AD_POOL_WORDS = AD_RUN_POOL };
#if AD_HAS_WATCHES && !AD_REPLAY && (defined(__APPLE__) || defined(__linux__))
#define AD_REACTOR 1
#if defined(__APPLE__)
#include <sys/event.h>
#elif !AD_NO_ALLOC
#include <sys/epoll.h>
#endif
/* The run owns the queue. Only active subscriptions have a valid tag.
 * Descriptor indices, unlike task slots, are never recycled within a run. */
typedef struct {
    int fd;
    uint64_t reading, writing, serial;
    uint64_t tags[AD_ADMISSION_FDS];
} ad_reactor;
#else
#define AD_REACTOR 0
#endif
#if AD_HAS_WATCHES
_Static_assert(AD_MAX_TASKS <= 64, "one I/O waiter bit per task");
#endif
enum { AD_OK, AD_DEADLOCK, AD_CLOSED, AD_CANCELLED, AD_LIMIT, AD_INVALID,
       AD_IO, AD_SHORT, AD_OVERFLOW, AD_CLOCK, AD_CLOSE, AD_LOST };
enum { AD_RECV_STRICT, AD_RECV_OR, AD_RECV_LISTEN, AD_RECV_DRAINED, AD_RECV_MUX };
enum { AD_READY, AD_RUNNING, AD_SEND, AD_RECV, AD_SLEEP, AD_READ, AD_WRITE,
       AD_JOIN, AD_DONE, AD_STOPPED, AD_DRAIN, AD_FREE, AD_RACE, AD_SETTLE, AD_NEXT };
typedef struct {
    int32_t v[AD_LOCALS], message[AD_LOCALS], result;
    int pc, state, dst, join_id;
#if AD_HAS_FAILURE
    int failure_width, observed;
#endif
#if AD_HAS_SCOPE
    int parent, group, active;
#endif
    int io_id, width, have;
#if AD_HAS_READ_BUFFER
    int read_base, read_capacity, read_count, read_limit;
#elif AD_HAS_OWNED_BUFFER
    int read_capacity, read_count, read_limit;
#endif
#if AD_HAS_OWNED_BUFFER
    uint8_t *owned_buffer;
#if AD_OWNER_SLOTS > 1
    uint8_t owned_active_slot, owned_order_count;
    uint8_t owned_order[AD_OWNER_SLOTS];
    ad_owned_saved owned_saved[AD_OWNER_SLOTS];
#endif
#endif
    uint32_t prefix;
    uint64_t deadline, ticket;
    int ids[AD_ARMS], arms, selected, rotation, receive_mode, message_width;
} ad_task;
typedef struct {
    int capacity, head, size, closed, tag, width, offset;
#if AD_HAS_SCOPE
    int group;
#endif
} ad_channel;
typedef struct {
    ad_task tasks[AD_MAX_TASKS];
#if AD_BORROWED_INPUT
    const uint8_t *input;
#endif
#if AD_PROFILE
    struct AD_METRICS *metrics;
#endif
#if AD_HAS_SCOPE
    /* Group zero lasts for the run. An open lexical scope has one owner. */
    struct { int owner, previous, live; } scopes[AD_MAX_SCOPES + 1];
    int order[AD_MAX_TASKS], norder;
#if AD_PRIVATE_AWAIT
    /* A private invocation owns an ID until lexical release. It has
     * no task frame, run-queue entry, waiters or public handle. */
    uint8_t held[AD_MAX_TASKS];
#if AD_HAS_COMPLETIONS
    uint8_t pending[AD_MAX_TASKS];
#endif
#endif
#endif
    ad_channel channels[AD_MAX_CHANNELS];
    int32_t pool[AD_POOL_WORDS];
#if AD_HAS_READ_BUFFER
    int read_words;
#endif
    int fds[AD_MAX_FDS], owners[AD_MAX_FDS];
    int queue[AD_MAX_TASKS], head, ready, count, nchan, nfds, pool_used;
    int error, detail, cleanup;
    uint64_t ticket;
#if AD_HAS_WATCHES
    uint64_t io_waiters;
#endif
#if AD_REACTOR
    ad_reactor reactor;
#endif
#if AD_REPLAY
    struct AD_PLAN *plan;
    uint64_t eof;
#endif
#if AD_NO_ALLOC && AD_HAS_TIMER && !defined(__linux__)
    uint32_t timebase[2];
#endif
} ad_run;

/* Volatile stores keep bounded transfers free of implicit memcpy calls.
 * Copy backwards when the destination may overlap the source. */
static void ad_copy(int32_t *dst, const int32_t *src, int width)
{
    volatile int32_t *out = dst;
    int i;
    if ((uintptr_t)dst > (uintptr_t)src) {
        for (i = width; i > 0; --i) out[i - 1] = src[i - 1];
    } else {
        for (i = 0; i < width; ++i) out[i] = src[i];
    }
}

#if AD_HAS_MUX
/* A parked listener has no pending send or fallback. Reuse its scratch
 * words for the immutable descriptions of up to eight sources. */
enum { AD_M_CHANNEL, AD_M_TASK, AD_M_CURSOR, AD_M_READ, AD_M_WRITE,
       AD_M_AFTER, AD_M_EVERY, AD_M_IDLE };
#define AD_M_KIND(t, i)  ((t)->message[5 * (i)])
#define AD_M_SLOT(t, i)  ((t)->message[5 * (i) + 1])
#define AD_M_META(t, i)  ((t)->message[5 * (i) + 2])
#define AD_M_WIDTH(t, i) ((t)->message[5 * (i) + 3])
#define AD_M_SUCCESS(t, i) ((t)->message[5 * (i) + 4])
_Static_assert(5 * AD_ARMS <= AD_LOCALS, "listener scratch capacity");
static int ad_mux_parked(ad_task *t) {
    return t->state == AD_RECV && t->receive_mode == AD_RECV_MUX;
}
static int ad_mux_scan(ad_run *r, ad_task *t, uint64_t *next, int commit);
#endif

/* The compiler specializes host capabilities for each generated program. */
#if AD_HAS_IO || AD_REPLAY
/* Access bits for the statically observed use of a descriptor slot. */
static int ad_slot_access(int index);
#endif
#if defined(__linux__) && defined(__aarch64__) && AD_NO_ALLOC && AD_HAS_RACE
/* Keep the large race dispatcher's stack checks local to their exits.
 * LLVM 22 can otherwise share a comparison beyond the ELF proof window. */
__attribute__((disable_tail_calls))
#endif
#if AD_LOCAL_STEPS
static void ad_step(ad_run *r, ad_task **current);
#else
static void ad_step(ad_run *r, ad_task *t);
#endif
/* runtime.c. Set deadline to zero for no timeout. A running task is
 * requeued automatically unless a helper parks or finishes it. */
static void ad_fail(ad_run *r, int error, int detail);
static void ad_wake(ad_run *r, ad_task *t);
static int ad_deadline(ad_run *r, ad_task *t, int32_t ms);
static void ad_spawn(ad_run *r, ad_task *t, int pc, int dst, uint64_t move_mask);
static void ad_finish(ad_run *r, ad_task *t, int32_t result);
static void ad_join(ad_run *r, ad_task *t, int id, int dst, int success, int32_t ms);
static void ad_cancel(ad_run *r, ad_task *t, int id);
static void ad_sleep(ad_run *r, ad_task *t, int32_t ms);
#if AD_HAS_READ
static void ad_read(ad_run *r, ad_task *t, int id, int width, int dst);
#endif
#if AD_HAS_WRITE
static void ad_write(ad_run *r, ad_task *t, int id, int32_t value, int width, int dst);
#endif
static void ad_execute(ad_run *r, int32_t *const *slots, int nslots);
/* channels.c. dst is always a valid local. A receive stores the zero-based
 * arm in selected or -1 for a timeout or closed fallback. */
static void ad_channel_new(ad_run *r, ad_task *t, int capacity, int tag, int width, int dst);
#if AD_HAS_SCOPE
static void ad_release_channels(ad_run *r, int group);
#endif
static void ad_send(ad_run *r, ad_task *t, int id, int tag, int width,
                    const int32_t *value, int32_t ms, int dst);
static void ad_recv(ad_run *r, ad_task *t, const int *ids, int arms, int tag,
                    int width, int dst, int32_t ms, const int32_t *fallback, int receive_mode);
static void ad_close(ad_run *r, int id);
