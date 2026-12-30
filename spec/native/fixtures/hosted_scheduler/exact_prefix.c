#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "exact_prefix:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define READ EXACT_PREFIX_REPLAY_READ
#define FAULT EXACT_PREFIX_REPLAY_READ_ERROR
#define END EXACT_PREFIX_REPLAY_EOF

static void add(struct exact_prefix_replay_plan *p, int ms, int op, int value)
{
    p->events[p->count++] = (struct exact_prefix_replay_event){ms, 0, op, value};
}

/* Prime the buffer with a longer, different prefix. Every terminal outcome
 * must replace that extent, even a clean EOF or a fault before byte one. */
static void check(int limit, int bytes, int splits, int op, int code, int later,
                  int probe, int status, int value, int detail)
{
    struct exact_prefix_replay_plan p = {0};
    struct exact_prefix_replay_result out = {0};
    int at = 1;
    for (int i = 0; i < 8; ++i) add(&p, 0, READ, 240 + i);
    for (int i = 0; i < bytes; ++i) {
        if (i && (splits & (1 << (i - 1)))) ++at;
        add(&p, at, READ, probe == 4 && i == 3 ? 255 : i + 1);
    }
    if (op) add(&p, at += later, op, code);
    int consumed = p.count;
    if (op != END) {
        add(&p, at, READ, 222);
        add(&p, at, FAULT, EIO);
    }
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int result = exact_prefix_replay(limit, probe, &p, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(result == status && out.value == value && out.detail == detail && !out.cleanup);
    CHECK(p.consumed == (UINT64_C(1) << consumed) - 1);
    CHECK(p.elapsed_ms == (uint64_t)(consumed == 8 ? 0 : at));
    CHECK(p.closed == (code == EBADF ? 0u : 1u));
}

static void native_prefix(int bytes)
{
    int fds[2];
    unsigned char data[] = {240, 241, 242, 243, 244, 245, 246, 247, 1, 2, 3, 4, 222};
    CHECK(pipe(fds) == 0 && fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
    int32_t slot = fds[0];
    int monitor = dup(slot), count = 8 + bytes + (bytes == 4);
    CHECK(monitor >= 0 && write(fds[1], data, count) == count && close(fds[1]) == 0);
    struct exact_prefix_result out = {0};
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = exact_prefix(&slot, 4, 0, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == EXACT_PREFIX_OK && !out.cleanup && !out.detail && slot == -1);
    CHECK(out.value == (bytes == 4 ? 1030 : bytes ? 1001 + bytes * 110 : 0));
    unsigned char next;
    CHECK(read(monitor, &next, 1) == (bytes == 4));
    CHECK(bytes != 4 || next == 222);
    CHECK(close(monitor) == 0);
}

/* A subsequent ordinary read still reports a run-wide failure. In the
 * packed case the first byte equals the internal buffered mode value. */
static void check_legacy(int probe)
{
    struct exact_prefix_replay_plan p = {0};
    struct exact_prefix_replay_result out = {0};
    for (int i = 0; i < 8; ++i) add(&p, 0, READ, i);
    add(&p, 0, FAULT, ECONNRESET);
    if (probe == 3) add(&p, 1, READ, 1);
    add(&p, 2, FAULT, EIO);
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = exact_prefix_replay(4, probe, &p, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == EXACT_PREFIX_REPLAY_IO && out.detail == EIO && !out.cleanup && !out.value);
    CHECK(p.consumed == (UINT64_C(1) << p.count) - 1 && p.elapsed_ms == 2 && p.closed == 1);
}

static void check_followup(int error, int op, int byte)
{
    struct exact_prefix_replay_plan p = {0};
    struct exact_prefix_replay_result out = {0};
    for (int i = 0; i < 8; ++i) add(&p, 0, READ, i);
    add(&p, 1, FAULT, error);
    add(&p, 1, op, byte);
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = exact_prefix_replay(4, 5, &p, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == EXACT_PREFIX_REPLAY_OK && out.value == error + byte && !out.cleanup && !out.detail);
    CHECK(p.consumed == (UINT64_C(1) << p.count) - 1 && p.elapsed_ms == 1 && p.closed == 1);
}

int main(void)
{
    alarm(10);
    check_followup(ECONNRESET, END, 0);
    check_followup(EIO, READ, 42);
    check_legacy(2);
    check_legacy(3);
    check(1, 1, 0, 0, 0, 0, 0, EXACT_PREFIX_REPLAY_OK, 1002, 0);
    check(8, 8, 127, 0, 0, 0, 0, EXACT_PREFIX_REPLAY_OK, 8009, 0);
    for (int n = 0; n <= 4; ++n) native_prefix(n);
    /* Every partition of 01 02 03 04 must decode to 258 + 772.
     * Replace byte four with FF and require the decoder to see it. */
    for (int mask = 0; mask < 8; ++mask) {
        check(4, 4, mask, 0, 0, 0, 0, EXACT_PREFIX_REPLAY_OK, 1030, 0);
        check(4, 4, mask, 0, 0, 0, 4, EXACT_PREFIX_REPLAY_OK, -255, 0);
    }
    for (int n = 0; n < 4; ++n) {
        for (int delay = 0; delay <= 1; ++delay) {
            check(4, n, 7, END, 0, delay, 0, EXACT_PREFIX_REPLAY_OK, n ? 1001 + n * 110 : 0, 0);
            check(4, n, 7, FAULT, 513, delay, 0, EXACT_PREFIX_REPLAY_OK, 51300 + n * 11, 0);
            check(4, n, 7, FAULT, EIO, delay, 1, EXACT_PREFIX_REPLAY_INVALID, 0, n);
        }
        check(4, n, 7, FAULT, EBADF, 0, 0, EXACT_PREFIX_REPLAY_LOST, 0, EBADF);
    }
    const int invalid[] = {-1, 0, 9, INT32_MAX};
    for (unsigned i = 0; i < sizeof(invalid) / sizeof(*invalid); ++i)
        check(invalid[i], 0, 0, 0, 0, 0, 0, EXACT_PREFIX_REPLAY_INVALID, 0, invalid[i]);
    return 0;
}
