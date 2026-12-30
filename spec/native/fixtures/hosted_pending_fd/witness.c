#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#ifdef __cplusplus
#include <type_traits>
static_assert(std::is_same_v<decltype(&pump),
    int32_t (*)(struct pump_state *, int32_t, int32_t *, int32_t *)>);
#else
_Static_assert(_Generic(&pump,
    int32_t (*)(struct pump_state *, int32_t, int32_t *, int32_t *): 1, default: 0),
    "expected the resumable descriptor ABI");
#endif

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "line %d: %s\n", __LINE__, #expr); _exit(1); \
} } while (0)

enum { SENTINEL = -987654321, GUARD = 1234567 };
struct guarded {
    int32_t before, value, after;
};
#define GUARDED(value) {GUARD, (value), GUARD}

static void step(struct pump_state *state, int32_t action, int32_t *slot,
                 struct guarded *out, int32_t status, int32_t expected)
{
    const int32_t result = pump(state, action, slot, &out->value);
    if (result != status || out->value != expected) {
        fprintf(stderr, "action %d: got %d/%d, expected %d/%d\n",
                action, result, out->value, status, expected);
        _exit(2);
    }
    CHECK(out->before == GUARD && out->after == GUARD);
}

static void nonblocking(int fd, int enabled)
{
    int flags = fcntl(fd, F_GETFL);
    CHECK(flags >= 0);
    CHECK(fcntl(fd, F_SETFL, enabled ? flags | O_NONBLOCK : flags & ~O_NONBLOCK) == 0);
}

static void make_pipe(int p[2])
{
    CHECK(pipe(p) == 0);
    CHECK(p[0] > STDERR_FILENO && p[1] > STDERR_FILENO);
    nonblocking(p[0], 1);
}

static void ready(int fd, int expected)
{
    struct pollfd p = {fd, POLLIN, 0};
    int count;
    do {
        count = poll(&p, 1, 0);
    } while (count < 0 && errno == EINTR);
    CHECK(count == expected);
    if (expected) CHECK(p.revents & (POLLIN | POLLHUP));
}

/* Reuse exactly the number that just closed. No later action can touch it. */
static void terminal(struct pump_state *state, int fd)
{
    CHECK(fcntl(fd, F_GETFD) == -1 && errno == EBADF);
    const int spare = open("/dev/null", O_RDONLY);
    CHECK(spare >= 0);
    if (spare != fd) {
        CHECK(dup2(spare, fd) == fd);
        CHECK(close(spare) == 0);
    }
    int32_t slot = fd;
    struct guarded out = GUARDED(SENTINEL);
    step(state, PUMP_RESUME, NULL, &out, PUMP_INVALID, SENTINEL);
    step(state, PUMP_CANCEL, NULL, &out, PUMP_INVALID, SENTINEL);
    step(state, PUMP_START, &slot, &out, PUMP_INVALID, SENTINEL);
    CHECK(slot == fd && fcntl(fd, F_GETFD) >= 0 && close(fd) == 0);
}

static void invalid_inputs(void)
{
    struct pump_state state = {{0}};
    struct guarded out = GUARDED(SENTINEL);
    int p[2];
    make_pipe(p);
    struct guarded slot = GUARDED(p[0]);
    step(NULL, PUMP_START, &slot.value, &out, PUMP_INVALID, SENTINEL);
    step(&state, PUMP_START, NULL, &out, PUMP_INVALID, SENTINEL);
    CHECK(pump(&state, PUMP_START, &slot.value, NULL) == PUMP_INVALID);
    step(&state, PUMP_START, &slot.value, &slot, PUMP_INVALID, p[0]);
    /* Neither alias can be dereferenced as int32_t. Reject before access. */
    int32_t *first = (int32_t *)(void *)&state;
    int32_t *last = (int32_t *)(void *)((unsigned char *)&state + sizeof(state) - sizeof(int32_t));
    CHECK(pump(&state, PUMP_START, first, &out.value) == PUMP_INVALID);
    CHECK(pump(&state, PUMP_START, &slot.value, last) == PUMP_INVALID);
    step(&state, INT32_MAX, &slot.value, &out, PUMP_INVALID, SENTINEL);
    step(&state, PUMP_RESUME, NULL, &out, PUMP_INVALID, SENTINEL);
    step(&state, PUMP_CANCEL, NULL, &out, PUMP_INVALID, SENTINEL);
    CHECK(slot.value == p[0] && fcntl(p[0], F_GETFD) >= 0);

    step(&state, PUMP_START, &slot.value, &out, PUMP_PENDING, SENTINEL);
    CHECK(slot.value == -1 && slot.before == GUARD && slot.after == GUARD);
    step(&state, PUMP_START, &slot.value, &out, PUMP_INVALID, SENTINEL);
    step(&state, PUMP_RESUME, &slot.value, &out, PUMP_INVALID, SENTINEL);
    step(&state, PUMP_CANCEL, &slot.value, &out, PUMP_INVALID, SENTINEL);
    CHECK(pump(&state, PUMP_RESUME, NULL, NULL) == PUMP_INVALID);
    CHECK(pump(&state, PUMP_CANCEL, NULL, NULL) == PUMP_INVALID);

    /* White-box bounds probe. Invalid saved lengths must never reach read.
     * Cancellation still owns the descriptor and needs no valid prefix. */
    state.opaque[2] = 2;
    step(&state, PUMP_RESUME, NULL, &out, PUMP_INVALID, SENTINEL);
    state.opaque[2] = UINT64_MAX;
    step(&state, PUMP_RESUME, NULL, &out, PUMP_INVALID, SENTINEL);
    step(&state, PUMP_CANCEL, NULL, &out, PUMP_CANCELLED, 0);
    terminal(&state, p[0]);
    CHECK(close(p[1]) == 0);
}

static void acquisition(void)
{
    struct pump_state negative = {{0}}, state = {{0}};
    struct guarded out = GUARDED(SENTINEL);
    int32_t slot = INT32_MIN;
    step(&negative, PUMP_START, &slot, &out, PUMP_DONE, -101);
    CHECK(slot == INT32_MIN);
    out.value = SENTINEL;
    step(&negative, PUMP_RESUME, NULL, &out, PUMP_INVALID, SENTINEL);

    int p[2];
    make_pipe(p);
    const int stale = dup(p[0]);
    CHECK(stale >= 0 && close(stale) == 0);
    slot = stale;
    step(&state, PUMP_START, &slot, &out, PUMP_NOT_NONBLOCKING, SENTINEL);
    CHECK(slot == stale);
    slot = p[0];
    nonblocking(p[0], 0);
    step(&state, PUMP_START, &slot, &out, PUMP_NOT_NONBLOCKING, SENTINEL);
    CHECK(slot == p[0] && fcntl(p[0], F_GETFD) >= 0);
    nonblocking(p[0], 1);
    step(&state, PUMP_START, &slot, &out, PUMP_PENDING, SENTINEL);
    CHECK(slot == -1 && close(p[1]) == 0);
    step(&state, PUMP_RESUME, NULL, &out, PUMP_DONE, 0);
    terminal(&state, p[0]);
}

/* The writer may already be gone when START first inspects the stream. */
static void immediate_eof(void)
{
    const int expected[] = {0, -201, 0x1234};
    for (int n = 0; n <= 2; ++n) {
        int p[2];
        make_pipe(p);
        struct pump_state state = {{0}};
        struct guarded out = GUARDED(SENTINEL);
        int32_t slot = p[0];
        CHECK(write(p[1], "\x12\x34", (size_t)n) == n && close(p[1]) == 0);
        step(&state, PUMP_START, &slot, &out, PUMP_DONE, expected[n]);
        CHECK(slot == -1);
        terminal(&state, p[0]);
    }
}

static void interleaved(void)
{
    struct pump_state a = {{0}}, b = {{0}}, copy;
    struct guarded out_a = GUARDED(SENTINEL), out_b = GUARDED(SENTINEL);
    struct guarded scratch = GUARDED(SENTINEL);
    int pa[2], pb[2];
    make_pipe(pa);
    make_pipe(pb);
    int32_t slot_a = pa[0], slot_b = pb[0];
    step(&a, PUMP_START, &slot_a, &out_a, PUMP_PENDING, SENTINEL);
    step(&b, PUMP_START, &slot_b, &out_b, PUMP_PENDING, SENTINEL);
    CHECK(slot_a == -1 && slot_b == -1);
    /* Later calls must not depend on either original slot or output. */
    slot_a = INT32_MIN;
    slot_b = INT32_MAX;
    ready(pa[0], 0);
    CHECK(write(pa[1], "\x12", 1) == 1);
    ready(pa[0], 1);
    step(&a, PUMP_RESUME, NULL, &scratch, PUMP_PENDING, SENTINEL);
    ready(pa[0], 0);
    CHECK(write(pb[1], "\x80\x01\x01", 3) == 3);
    step(&b, PUMP_RESUME, NULL, &scratch, PUMP_PENDING, SENTINEL);
    CHECK(out_a.value == SENTINEL && out_b.value == SENTINEL);

    memcpy(&copy, &a, sizeof(copy));
    step(&copy, PUMP_RESUME, NULL, &scratch, PUMP_INVALID, SENTINEL);
    step(&copy, PUMP_CANCEL, NULL, &scratch, PUMP_INVALID, SENTINEL);
    step(&copy, PUMP_START, &slot_a, &scratch, PUMP_INVALID, SENTINEL);
    CHECK(fcntl(pa[0], F_GETFD) >= 0 && fcntl(pb[0], F_GETFD) >= 0);

    CHECK(write(pa[1], "\x34\x00\xff\xab", 4) == 4);
    step(&a, PUMP_RESUME, NULL, &scratch, PUMP_PENDING, SENTINEL);
    CHECK(close(pb[1]) == 0);
    ready(pb[0], 1);
    step(&b, PUMP_RESUME, NULL, &out_b, PUMP_DONE, -201);
    terminal(&b, pb[0]);
    CHECK(write(pa[1], "\xcd\xff\xff", 3) == 3 && close(pa[1]) == 0);
    ready(pa[0], 1);
    step(&a, PUMP_RESUME, NULL, &out_a, PUMP_DONE, 0x1234 + 0xff + 0xabcd + 0xffff);
    CHECK(slot_a == INT32_MIN && slot_b == INT32_MAX);
    CHECK(out_b.value == -201 && scratch.value == SENTINEL);
    terminal(&a, pa[0]);
}

static void changed_flags(int cancel)
{
    struct pump_state state = {{0}};
    struct guarded out = GUARDED(SENTINEL);
    int p[2];
    make_pipe(p);
    int32_t slot = p[0];
    CHECK(write(p[1], "\x80", 1) == 1);
    step(&state, PUMP_START, &slot, &out, PUMP_PENDING, SENTINEL);
    nonblocking(p[0], 0);
    step(&state, PUMP_RESUME, NULL, &out, PUMP_NOT_NONBLOCKING, SENTINEL);
    CHECK(fcntl(p[0], F_GETFD) >= 0);
    if (cancel) {
        step(&state, PUMP_CANCEL, NULL, &out, PUMP_CANCELLED, 0);
        CHECK(close(p[1]) == 0);
    } else {
        nonblocking(p[0], 1);
        CHECK(write(p[1], "\x42", 1) == 1 && close(p[1]) == 0);
        step(&state, PUMP_RESUME, NULL, &out, PUMP_DONE, 0x8042);
    }
    CHECK(slot == -1);
    terminal(&state, p[0]);
}

int main(void)
{
    alarm(10);
    invalid_inputs();
    acquisition();
    immediate_eof();
    interleaved();
    changed_flags(1);
    changed_flags(0);
    return 0;
}
