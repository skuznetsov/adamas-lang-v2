#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { \
    if (!(e)) { \
        fprintf(stderr, "exact_observation:%d: %s\n", __LINE__, #e); \
        return __LINE__; \
    } \
} while (0)

static int check_native(const unsigned char *bytes, size_t length,
                        int32_t mode, int32_t expected)
{
    int pipe_fd[2];
    struct exact_observation_result out = {0};
    CHECK(pipe(pipe_fd) == 0);
    CHECK(fcntl(pipe_fd[0], F_SETFL, O_NONBLOCK) == 0);
    if (length)
        CHECK(write(pipe_fd[1], bytes, length) == (ssize_t)length);
    CHECK(close(pipe_fd[1]) == 0);
    int read_fd = pipe_fd[0];
    int32_t slot = read_fd;

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = exact_observation(&slot, mode, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == (mode == 1 ? EXACT_OBSERVATION_INVALID : EXACT_OBSERVATION_OK) && slot == -1);
    CHECK(out.value == expected && out.detail == (mode == 1 ? 2 : 0) && !out.cleanup);
    errno = 0;
    CHECK(fcntl(read_fd, F_GETFD) == -1 && errno == EBADF);
    return 0;
}

static int check_replay(int32_t mode,
                        const struct exact_observation_replay_event *events,
                        uint32_t count, int32_t expected, uint64_t elapsed,
                        uint64_t consumed)
{
    struct exact_observation_replay_plan plan = {0};
    struct exact_observation_replay_result out = {0};
    CHECK(count <= sizeof(plan.events) / sizeof(plan.events[0]));
    for (uint32_t i = 0; i < count; ++i)
        plan.events[plan.count++] = events[i];

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = exact_observation_replay(mode, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == (mode == 1 ? EXACT_OBSERVATION_REPLAY_INVALID : EXACT_OBSERVATION_REPLAY_OK));
    CHECK(out.value == expected && out.detail == (mode == 1 ? 2 : 0) && !out.cleanup);
    CHECK(plan.elapsed_ms == elapsed && plan.consumed == consumed);
    CHECK(plan.closed == UINT64_C(1));
    return 0;
}

int main(void)
{
    static const unsigned char pair[] = {10, 20};
    static const unsigned char one[] = {7};
    struct exact_observation_replay_event success[] = {
        {1, 0, EXACT_OBSERVATION_REPLAY_READ, 10},
        {2, 0, EXACT_OBSERVATION_REPLAY_READ, 20},
    };
    struct exact_observation_replay_event end[] = {
        {3, 0, EXACT_OBSERVATION_REPLAY_EOF, 0},
    };
    struct exact_observation_replay_event truncated[] = {
        {1, 0, EXACT_OBSERVATION_REPLAY_READ, 7},
        {4, 0, EXACT_OBSERVATION_REPLAY_EOF, 0},
    };
    struct exact_observation_replay_event failed[] = {
        {1, 0, EXACT_OBSERVATION_REPLAY_READ, 7},
        {4, 0, EXACT_OBSERVATION_REPLAY_READ_ERROR, EIO},
    };
    struct exact_observation_replay_event cancelled[] = {
        {0, 0, EXACT_OBSERVATION_REPLAY_READ, 7},
        {5, 0, EXACT_OBSERVATION_REPLAY_READ_ERROR, EIO},
    };

    alarm(10);
    CHECK(!check_native(pair, sizeof(pair), 0, 133652));
    CHECK(!check_native(NULL, 0, 0, 1000));
    CHECK(!check_native(one, sizeof(one), 0, 2001));
    CHECK(!check_native(one, sizeof(one), 1, 0));
    CHECK(!check_native(one, sizeof(one), 2, 4002));

    CHECK(!check_replay(0, success, 2, 133652, 2, UINT64_C(3)));
    CHECK(!check_replay(0, end, 1, 1000, 3, UINT64_C(1)));
    CHECK(!check_replay(0, truncated, 2, 2001, 4, UINT64_C(3)));
    CHECK(!check_replay(0, failed, 2, 3051, 4, UINT64_C(3)));
    CHECK(!check_replay(1, failed, 2, 0, 4, UINT64_C(3)));
    CHECK(!check_replay(2, failed, 2, 6102, 4, UINT64_C(3)));
    /* Cancellation follows the first byte at t=0; the later EIO is untouched. */
    CHECK(!check_replay(3, cancelled, 2, 4000, 2, UINT64_C(1)));
    return 0;
}
