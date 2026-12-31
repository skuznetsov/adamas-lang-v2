#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "record_stream:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define CAPACITY 5
#define READ RECORD_STREAM_REPLAY_READ
#define END RECORD_STREAM_REPLAY_EOF
#define FAULT RECORD_STREAM_REPLAY_READ_ERROR

/* Read whole records independently of the scheduler's buffer and cursor.
 * Each of the six input bytes and the record boundary has a unique digit. */
static int append(int value, const uint8_t *p, int n)
{
    static const int token[256] = {[0] = 1, [10] = 2, [13] = 3, ['A'] = 4, ['B'] = 5, [255] = 6};
    for (int i = 0; i < n; ++i) {
        CHECK(token[p[i]]);
        value = value * 8 + token[p[i]];
    }
    return value * 8;
}

struct answer { int value, consumed; };

static struct answer reference(const uint8_t *bytes, int count, int raw, int fault)
{
    int value = 1, start = 0;
    for (int i = 0; i < count; ++i) {
        if (bytes[i] == (raw ? 0 : '\n')) {
            int size = i - start;
            if (!raw && size && bytes[i - 1] == '\r') --size;
            value = append(value, bytes + start, size);
            start = i + 1;
        } else if (i - start + 1 - (!raw && bytes[i] == '\r') > CAPACITY) {
            return (struct answer){-10000 - CAPACITY, i + 1};
        }
    }
    int tail = count - start;
    if (fault) value = -20000 - EIO * 100 - tail;
    else if (tail > CAPACITY) value = -10000 - CAPACITY; /* Pending CR becomes data at EOF. */
    else if (tail) value = append(value, bytes + start, tail);
    return (struct answer){value, count + 1};
}

static void check(const uint8_t *bytes, int count, int raw, int fault)
{
    CHECK(count >= 0 && count <= 7);
    struct answer expected = reference(bytes, count, raw, fault);
    if (!fault) {
        int fds[2];
        CHECK(pipe(fds) == 0 && fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
        CHECK(write(fds[1], bytes, (size_t)count) == count && close(fds[1]) == 0);
        int32_t slot = fds[0];
        struct record_stream_result out = {0};
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = record_stream(&slot, raw, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        CHECK(status == RECORD_STREAM_OK && slot == -1 && out.value == expected.value &&
              !out.detail && !out.cleanup);
    }

    /* Every subset of the gaps between bytes is a replay partition. */
    int partitions = count ? 1 << (count - 1) : 1;
    for (int cuts = 0; cuts < partitions; ++cuts) {
        struct record_stream_replay_plan plan = {0};
        struct record_stream_replay_result out = {0};
        int at = 0;
        for (int i = 0; i < count; ++i) {
            if (i && (cuts & (1 << (i - 1)))) ++at;
            plan.events[plan.count++] = (struct record_stream_replay_event){at, 0, READ, bytes[i]};
        }
        plan.events[plan.count++] = (struct record_stream_replay_event){at + 1, 0, fault ? FAULT : END, fault ? EIO : 0};
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = record_stream_replay(raw, &plan, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        CHECK(status == RECORD_STREAM_REPLAY_OK && !out.detail && !out.cleanup && out.value == expected.value);
        CHECK(plan.closed == 1 && plan.consumed == (UINT64_C(1) << expected.consumed) - 1);
        CHECK(plan.elapsed_ms == (uint64_t)plan.events[expected.consumed - 1].at_ms);
    }
}

#define CASE(text, raw, fault) check((const uint8_t *)(text), sizeof(text) - 1, raw, fault)

int main(void)
{
    alarm(15);
    CASE("", 0, 0);
    CASE("", 1, 0);
    CASE("A\r\n\n\r\0\xff", 0, 0);
    CASE("\0A\0\xff\r\nB", 1, 0);
    CASE("\r\n\r\n", 0, 0);
    CASE("A\0\0", 1, 0);
    CASE("A\nBBBAA", 0, 0);
    CASE("A\0BBBAA", 1, 0);
    CASE("A\r\nB\n", 0, 0);
    CASE("A\r\nB", 0, 1);
    CASE("A\0B\0", 1, 0);
    CASE("\r\r\n", 0, 0);
    CASE("A\r", 0, 1);
    CASE("ABABA\n", 0, 0);
    CASE("ABABA\r\n", 0, 0);
    CASE("ABAB\r\r\n", 0, 0);
    CASE("ABAB\r\n", 0, 0);
    CASE("ABABA\0", 1, 0);
    CASE("ABABA\r", 0, 0);
    CASE("ABABA\rB", 0, 0);
    CASE("ABABAB\n", 0, 0);
    CASE("ABABAB\0", 1, 0);
    CASE("", 0, 1);
    CASE("A\nB\r", 0, 1);
    CASE("A\0\xff\r", 1, 1);
    CASE("ABABA\r", 0, 1);

    /* Exhaust short sequences where an empty record, a pending CR and
     * a raw delimiter can all straddle a refill. */
    const uint8_t alphabet[] = {0, '\n', '\r', 'A'};
    uint8_t bytes[4];
    for (int n = 1; n <= 4; ++n) {
        for (int pattern = 0; pattern < (1 << (2 * n)); ++pattern) {
            for (int i = 0; i < n; ++i) bytes[i] = alphabet[(pattern >> (2 * i)) & 3];
            check(bytes, n, 0, 0);
            check(bytes, n, 1, 0);
        }
    }
    return 0;
}
