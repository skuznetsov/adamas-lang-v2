#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "split_stream:%d: %s\n", __LINE__, #x); _exit(1); } } while (0)

static int32_t feed(const char *data)
{
    int fd[2];
    CHECK(!pipe(fd) && !fcntl(fd[0], F_SETFL, O_NONBLOCK));
    CHECK(write(fd[1], data, strlen(data)) == (ssize_t)strlen(data) && !close(fd[1]));
    return fd[0];
}

static void check(const char *text, int mode, int expected)
{
    int32_t a = feed("x"), b = feed(text);
    struct records_result native = {0};
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = records(&a, &b, mode, &native);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(a == -1 && b == -1 && !native.cleanup);
    CHECK(status == (mode == 2 ? RECORDS_INVALID : RECORDS_OK));
    CHECK(native.value == expected && native.detail == (mode == 2 ? 2 : 0));

    struct records_replay_plan plan = {0};
    struct records_replay_result replay = {0};
    plan.events[plan.count++] = (struct records_replay_event){0, 0, RECORDS_REPLAY_READ, 'x'};
    for (int i = 0; text[i]; ++i)
        plan.events[plan.count++] = (struct records_replay_event){0, 1, RECORDS_REPLAY_READ, text[i]};
    plan.events[plan.count++] = (struct records_replay_event){1, 1, RECORDS_REPLAY_EOF, 0};
    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    status = records_replay(mode, &plan, &replay);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == (mode == 2 ? RECORDS_REPLAY_INVALID : RECORDS_REPLAY_OK));
    CHECK(replay.value == expected && replay.detail == native.detail && !replay.cleanup);
    int eof = mode == 0 && expected >= 0;
    CHECK(plan.closed == 3 && plan.elapsed_ms == (uint64_t)eof);
    CHECK(plan.consumed == (UINT64_C(1) << (plan.count - 1 + eof)) - 1);
    /* Both children park in launch order. Only the parser can resume. */
    int first[] = {-1, -1, -1}, last[] = {-1, -1, -1};
    for (int i = 0; i < plan.steps; ++i) {
        int task = plan.trace[i].task;
        CHECK(task >= 0 && task < 3);
        if (first[task] < 0) first[task] = i;
        last[task] = i;
    }
    CHECK(first[0] == 0 && first[1] > 0 && last[1] < first[2] && last[2] < last[0]);
}

int main(void)
{
    alarm(10);
    check("", 0, 0);
    check("1,2,3\r\n40,5\n", 0, 51);
    check("1,2\r\n3,4?", 0, -101);
    check("1,2,", 0, -100);
    check("1,2147483648", 0, -209);
    check("?", 1, 77);
    check("?", 2, 0);
    return 0;
}
