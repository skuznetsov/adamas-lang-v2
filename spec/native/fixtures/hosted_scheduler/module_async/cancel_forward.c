#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "cancel_forward:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static int closed_fd(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

static int check_native(void)
{
    int feed[2], ready[2];
    CHECK(pipe(feed) == 0 && pipe(ready) == 0);
    CHECK(nonblock(feed[0]) && nonblock(ready[0]) && nonblock(ready[1]));

    int32_t feed_slot = feed[0];
    int32_t ready_read_slot = ready[0];
    int32_t ready_write_slot = ready[1];
    struct cancel_forward_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = cancel_forward(&feed_slot, &ready_read_slot, &ready_write_slot, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == CANCEL_FORWARD_OK && out.value == 41 && !out.detail && !out.cleanup);
    CHECK(feed_slot == -1 && ready_read_slot == -1 && ready_write_slot == -1);
    CHECK(closed_fd(feed[0]) && closed_fd(ready[0]) && closed_fd(ready[1]));
    CHECK(close(feed[1]) == 0);
    return 0;
}

static int check_replay(void)
{
    struct cancel_forward_replay_plan plan = {0};
    struct cancel_forward_replay_result out = {0};
    plan.count = 2;
    plan.events[0] = (struct cancel_forward_replay_event){
        0, 2, CANCEL_FORWARD_REPLAY_WRITE, 0x5a};
    plan.events[1] = (struct cancel_forward_replay_event){
        0, 1, CANCEL_FORWARD_REPLAY_READ, 0x5a};

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = cancel_forward_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == CANCEL_FORWARD_REPLAY_OK && out.value == 41 && !out.detail && !out.cleanup);
    CHECK(plan.consumed == UINT64_C(3) && plan.closed == UINT64_C(7));
    CHECK(!plan.elapsed_ms && plan.steps > 0 && plan.steps <= CANCEL_FORWARD_REPLAY_MAX_STEPS);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native());
    CHECK(!check_replay());
    return 0;
}
