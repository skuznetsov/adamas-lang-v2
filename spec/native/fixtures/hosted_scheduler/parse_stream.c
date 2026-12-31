#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "parse_stream:%d: %s\n", __LINE__, text); _exit(1); } } while (0)

static void check(const char *text, int count, int index, int expected)
{
    int n = (int)strlen(text);
    struct render_replay_plan plan = {0};
    for (int i = 0; i < n; ++i)
        plan.events[plan.count++] = (struct render_replay_event){i + 1, 0, RENDER_REPLAY_READ, text[i]};
    if (count > n)
        plan.events[plan.count++] = (struct render_replay_event){n + 1, 0, RENDER_REPLAY_EOF, 0};
    struct render_replay_result replay = {0};
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    CHECK(!render_replay(count, index, &plan, &replay));
    CHECK(replay.value == expected && !replay.detail && !replay.cleanup);
    CHECK(plan.closed == 1 && plan.consumed == (UINT64_C(1) << plan.count) - 1);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);

    int pipefd[2];
    CHECK(!pipe(pipefd) && !fcntl(pipefd[0], F_SETFL, O_NONBLOCK));
    CHECK(write(pipefd[1], text, n) == n && !close(pipefd[1]));
    int32_t slot = pipefd[0];
    struct render_result native = {0};
    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    CHECK(!render(&slot, count, index, &native));
    CHECK(native.value == expected && !native.detail && !native.cleanup);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
}

static void spell(const char *text, const char *expected)
{
    for (int i = 0; expected[i]; ++i)
        check(text, (int)strlen(text), i, (int)strlen(expected) * 256 + expected[i]);
}

int main(void)
{
    spell("-0.0", "0.0");
    spell("0.0001", "0.0001");
    spell("0.00001", "1.0e-5");
    spell("1e14", "100000000000000.0");
    spell("1e15", "1.0e+15");
    spell("5.6843418860808015e-14", "5.684341886080802e-14");
    spell("-5e-324", "-5.0e-324");
    spell("-2.2250738585072014e-308", "-2.2250738585072014e-308");
    spell("1.7976931348623158e308", "1.7976931348623157e+308");
    check("1e+", 3, 0, -103);
    check("1e+", 4, 0, -403);
    check("1e999x", 6, 0, -105);
    check("1e999", 5, 0, -205);
    check("1e-999", 6, 0, -306);
    return 0;
}
