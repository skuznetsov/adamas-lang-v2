#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "slice_reader:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static const unsigned char bytes[] = {10, 20, 30, 40};

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static void check_native(int32_t mode, int32_t start, int32_t length, int32_t index,
                         int32_t inner_start, int32_t inner_length,
                         int expected_status, int32_t expected_detail, int32_t expected_value)
{
    int p[2], monitor, remaining = -1;
    int32_t slot;
    struct slice_reader_result out = {0};
    CHECK(pipe(p) == 0 && nonblock(p[0]));
    monitor = dup(p[0]);
    CHECK(monitor >= 0 && write(p[1], bytes, sizeof(bytes)) == (ssize_t)sizeof(bytes));
    CHECK(close(p[1]) == 0);
    slot = p[0];
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = slice_reader(&slot, mode, start, length, index, inner_start, inner_length, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == expected_status && slot == -1);
    CHECK(out.value == expected_value && out.detail == expected_detail && out.cleanup == 0);
    CHECK(ioctl(monitor, FIONREAD, &remaining) == 0 && remaining == 0);
    CHECK(close(monitor) == 0);
}

static void check_replay(int32_t mode, int32_t start, int32_t length, int32_t index,
                         int32_t inner_start, int32_t inner_length,
                         int expected_status, int32_t expected_detail, int32_t expected_value)
{
    struct slice_reader_replay_plan plan = {0};
    struct slice_reader_replay_result out = {0};
    plan.count = (mode == 2 || mode == 3) ? sizeof(bytes) + 1 : sizeof(bytes);
    for (unsigned i = 0; i < sizeof(bytes); ++i)
        plan.events[i] = (struct slice_reader_replay_event){0, 0, SLICE_READER_REPLAY_READ, bytes[i]};
    if (mode == 2 || mode == 3)
        plan.events[sizeof(bytes)] = (struct slice_reader_replay_event){0, 0, SLICE_READER_REPLAY_EOF, 0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = slice_reader_replay(mode, start, length, index, inner_start, inner_length, &plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == expected_status && out.value == expected_value && out.detail == expected_detail);
    CHECK(out.cleanup == 0 && plan.consumed == ((mode == 2 || mode == 3) ? UINT64_C(31) : UINT64_C(15)));
    CHECK(plan.closed == UINT64_C(1));
}

static void check(int32_t mode, int32_t start, int32_t length, int32_t index,
                  int32_t inner_start, int32_t inner_length,
                  int status, int32_t detail, int32_t value)
{
    int replay = status == SLICE_READER_OK ? SLICE_READER_REPLAY_OK : SLICE_READER_REPLAY_INVALID;
    check_native(mode, start, length, index, inner_start, inner_length, status, detail, value);
    check_replay(mode, start, length, index, inner_start, inner_length, replay, detail, value);
}

int main(void)
{
    alarm(10);
    check(0, 1, 2, 0, 1, 1, SLICE_READER_OK, 0, 5320);
    check(0, 4, 0, 0, 0, 0, SLICE_READER_OK, 0, 0);
    check(0, -1, 1, 0, 0, 0, SLICE_READER_INVALID, -1, 0);
    check(0, 0, -1, 0, 0, 0, SLICE_READER_INVALID, -1, 0);
    check(0, INT32_MAX, 0, 0, 0, 0, SLICE_READER_INVALID, INT32_MAX, 0);
    check(0, 0, INT32_MAX, 0, 0, 0, SLICE_READER_INVALID, INT32_MAX, 0);
    check(0, 1, 2, -1, 1, 1, SLICE_READER_INVALID, -1, 0);
    check(0, 1, 2, INT32_MAX, 1, 1, SLICE_READER_INVALID, INT32_MAX, 0);
    check(0, 1, 2, 0, -1, 1, SLICE_READER_INVALID, -1, 0);
    check(0, 1, 2, 0, 0, -1, SLICE_READER_INVALID, -1, 0);
    check(0, 1, 2, 0, INT32_MAX, 0, SLICE_READER_INVALID, INT32_MAX, 0);
    check(0, 1, 2, 0, 0, INT32_MAX, SLICE_READER_INVALID, INT32_MAX, 0);
    check(1, 0, 0, 0, 0, 0, SLICE_READER_OK, 0, 500);
    check(2, 0, 0, 0, 0, 0, SLICE_READER_OK, 0, 0);
    check(3, 0, 0, 0, 0, 0, SLICE_READER_OK, 0, 500);
    check(4, 0, 0, 0, 0, 0, SLICE_READER_INVALID, 0, 0);
    check(0, 1, 2, 2, 1, 1, SLICE_READER_INVALID, 2, 0);
    check(0, 1, 2, 0, 1, 2, SLICE_READER_INVALID, 2, 0);
    check(0, 1, 2, 0, 2, 0, SLICE_READER_OK, 0, 5020);
    return 0;
}
