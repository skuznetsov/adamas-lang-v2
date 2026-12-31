#include "scalar_export.h"
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "csv_resume:%d: %s\n", __LINE__, #x); _exit(1); } } while (0)
#define READ CSV_RESUME_REPLAY_READ
#define FAULT CSV_RESUME_REPLAY_READ_ERROR
#define END CSV_RESUME_REPLAY_EOF

static void check(const char *early, const char *late, int mode, int error, int expected, int finish)
{
    struct csv_resume_replay_plan p = {0};
    struct csv_resume_replay_result out = {0};
    p.events[p.count++] = (struct csv_resume_replay_event){0, 0, READ, 'x'};
    for (; *early; ++early)
        p.events[p.count++] = (struct csv_resume_replay_event){0, 1, READ, *early};
    int first = p.count;
    for (; *late; ++late)
        p.events[p.count++] = (struct csv_resume_replay_event){4, 1, READ, *late};
    p.events[p.count++] = (struct csv_resume_replay_event){5, 1, error ? FAULT : END, error};

    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = csv_resume_replay(mode, &p, &out);
    CHECK(allocations == heap_observed_allocations() && releases == heap_observed_releases());
    CHECK(status == (mode == 2 ? CSV_RESUME_REPLAY_INVALID : CSV_RESUME_REPLAY_OK));
    CHECK(out.detail == (mode == 2 ? 2 : 0) && !out.cleanup && out.value == expected);
    int n = finish == 2 ? first : finish == 4 ? p.count - 1 : p.count;
    CHECK(p.closed == 3 && p.consumed == (UINT64_C(1) << n) - 1);
    CHECK(p.elapsed_ms == (uint64_t)finish);
    int start[] = {-1, -1, -1};
    for (int i = 0; i < p.steps; ++i) {
        int task = p.trace[i].task;
        CHECK(task >= 0 && task < 3);
        if (start[task] < 0) start[task] = i;
    }
    CHECK(start[0] == 0 && start[1] > 0 && start[2] > start[1]);
}

int main(void)
{
    alarm(10);
    /* Initial row bytes, input at 4ms, mode, terminal fault, value, finish time. */
    check("", "", 0, 0, 0, 5);
    check("\"1\"\"2\",3\n4", "5,6\r\n7", 0, 0, '1' + '2' + 3 + 45 + 6 + 7, 5);
    check("\"1\"\"2\",3\n4", "5", 1, 0, 77, 2);
    check("\"1\"", "\"2\",3\n", 1, 0, 77, 2);
    check("\"1\"", "\"2\",3\n", 0, 0, '1' + '2' + 3, 5);
    check("\"1234567890\"\r", "\n", 1, 0, 77, 2);
    check("\"1234567890\"\r", "\n", 0, 0, 1234567890, 5);
    check("\"1234567890\"\r", "", 0, EIO, -1000 - EIO * 10 - 13, 5);
    check("\"12345678901", "\"", 0, 0, -12, 4);
    check("\"12345678901", "\n", 0, 0, -12, 4);
    check("1,2,\"3", "\"x", 6, 0, -207, 4);
    check("1,2,\"3", "\n4", 6, 0, -308, 5);
    check("1,2,\"3", "\n4", 6, EIO, -1000 - EIO * 10 - 8, 5);
    check("1,2,\"3", "\"x", 2, 0, 0, 4);
    check("1,\"2", "?\"\n", 0, 0, -101, 4);
    return 0;
}
