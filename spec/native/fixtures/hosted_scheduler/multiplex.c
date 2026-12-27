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
        fprintf(stderr, "multiplex:%d: %s\n", __LINE__, #test); \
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
    int input[2], output[2];
    CHECK(pipe(input) == 0 && pipe(output) == 0);
    CHECK(nonblock(input[0]) && nonblock(output[1]));
    const unsigned char source_byte = 0x52;
    CHECK(write(input[1], &source_byte, 1) == 1);

    int32_t source = input[0], sink = output[1];
    struct multiplex_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = multiplex(&source, &sink, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == MULTIPLEX_OK && out.value == 102 && !out.detail && !out.cleanup);
    CHECK(source == -1 && sink == -1 && closed_fd(input[0]) && closed_fd(output[1]));

    unsigned char written = 0;
    CHECK(read(output[0], &written, 1) == 1 && written == 0x5a);
    CHECK(read(output[0], &written, 1) == 0);
    CHECK(close(input[1]) == 0 && close(output[0]) == 0);
    return 0;
}

static int check_replay(void)
{
    struct multiplex_replay_plan plan = {0};
    struct multiplex_replay_result out = {0};
    plan.count = 2;
    plan.events[0].at_ms = 0;
    plan.events[0].slot = 0;
    plan.events[0].op = MULTIPLEX_REPLAY_READ;
    plan.events[0].byte = 0x52;
    plan.events[1].at_ms = 0;
    plan.events[1].slot = 1;
    plan.events[1].op = MULTIPLEX_REPLAY_WRITE;
    plan.events[1].byte = 0x5a;

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = multiplex_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == MULTIPLEX_REPLAY_OK && out.value == 102 && !out.detail && !out.cleanup);
    CHECK(plan.elapsed_ms == 3 && plan.consumed == UINT64_C(3) && plan.closed == UINT64_C(3));
    CHECK(plan.steps > 0 && plan.steps <= MULTIPLEX_REPLAY_MAX_STEPS);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native());
    CHECK(!check_replay());
    return 0;
}
