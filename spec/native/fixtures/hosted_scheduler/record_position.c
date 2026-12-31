#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "record_position:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define READ RECORD_POSITION_REPLAY_READ
#define END RECORD_POSITION_REPLAY_EOF
#define FAULT RECORD_POSITION_REPLAY_READ_ERROR

static void check(const char *bytes, int n, int fault, int expected)
{
    if (!fault) {
        int fds[2];
        CHECK(!pipe(fds) && !fcntl(fds[0], F_SETFL, O_NONBLOCK));
        CHECK(write(fds[1], bytes, (size_t)n) == n && !close(fds[1]));
        struct record_position_result out = {0};
        uint64_t a = heap_observed_allocations(), b = heap_observed_releases();
        int status = record_position(&fds[0], &out);
        CHECK(a == heap_observed_allocations() && b == heap_observed_releases());
        CHECK(status == RECORD_POSITION_OK && fds[0] == -1 && !out.cleanup && !out.detail);
        if (out.value != expected) fprintf(stderr, "native size %d: %d != %d\n", n, out.value, expected);
        CHECK(out.value == expected);
    }

    /* All partitions through ten bytes, then all single cuts, together
     * and bytewise. The first break can leave an entire packet buffered. */
    int partitions = n == 0 ? 1 : n <= 10 ? 1 << (n - 1) : n + 1;
    for (int k = 0; k < partitions; ++k) {
        struct record_position_replay_plan plan = {0};
        struct record_position_replay_result out = {0};
        int at = 0;
        for (int i = 0; i < n; ++i) {
            if (i && (n <= 10 ? (k & (1 << (i - 1))) : k == i || k == n)) ++at;
            plan.events[plan.count++] = (struct record_position_replay_event){at, 0, READ, bytes[i]};
        }
        plan.events[plan.count++] = (struct record_position_replay_event){at + 1, 0, fault ? FAULT : END, fault};
        uint64_t a = heap_observed_allocations(), b = heap_observed_releases();
        int status = record_position_replay(&plan, &out);
        CHECK(a == heap_observed_allocations() && b == heap_observed_releases());
        CHECK(status == RECORD_POSITION_REPLAY_OK && !out.cleanup && !out.detail);
        if (out.value != expected) fprintf(stderr, "replay size %d split %d: %d != %d\n", n, k, out.value, expected);
        CHECK(out.value == expected && plan.closed == 1);
        CHECK(plan.consumed == (UINT64_C(1) << plan.count) - 1);
    }
}

#define CASE(s, fault, expected) check(s, (int)sizeof(s) - 1, fault, expected)

int main(void)
{
    alarm(15);
    CASE("", 0, 0);
    CASE("abc", 0, 4);
    CASE("a\n", 0, 2);
    CASE("a\r\nbb", 0, 23);
    CASE("a\nb\0c\nd", 0, 2222);
    CASE("\n\0,\n\n", 0, 11111);
    CASE("a\r\nbb\0x\nz\n", 0, 2322);
    CASE("a\nb\0\"x\"\"y\",Z\n\"a\nb\"", 0, 22424);
    CASE("a\nb\0\"abc\r\ndef\",X\nZ\n", 0, 22922);
    CASE("a\nb\0x\n\"y", 0, -3002);
    CASE("a\nb\0x\n\"y", EIO, -2000 - EIO * 10 - 2);
    CASE("a\nb", EIO, -1000 - EIO * 10 - 1);
    return 0;
}
