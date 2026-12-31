#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "csv_stream:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define CAPACITY 12
#define READ CSV_STREAM_REPLAY_READ
#define END CSV_STREAM_REPLAY_EOF
#define FAULT CSV_STREAM_REPLAY_READ_ERROR

enum state { FIELD_START, UNQUOTED, QUOTED, AFTER_QUOTE };

static int32_t token(int32_t digest, int digit)
{
    CHECK(digest >= 0 && digest < 100000000);
    return digest * 10 + digit;
}

static int32_t field_end(int32_t digest)
{
    return token(digest, 8);
}

static int32_t row_end(int32_t digest)
{
    return token(digest, 9);
}

static int32_t decoded_byte(int32_t digest, uint8_t byte)
{
    int digit;
    switch (byte) {
    case 'A': digit = 1; break;
    case 'B': digit = 2; break;
    case '\r': digit = 3; break;
    case '\n': digit = 4; break;
    case '"': digit = 5; break;
    case ',': digit = 6; break;
    default: digit = 7; break;
    }
    return token(digest, digit);
}

/* This oracle parses a complete byte prefix directly. It keeps no scheduler
 * cursor, read buffer, or refill state, and emits only decoded field bytes. */
static int32_t reference(const uint8_t *bytes, int count, int failed)
{
    int32_t digest = 0;
    int start = 0;

    for (;;) {
        int i = start;
        int raw = 0;
        enum state mode = FIELD_START;
        int ended = 0;

        while (i < count) {
            uint8_t byte = bytes[i];

            if (mode != QUOTED && byte == '\n') {
                digest = row_end(field_end(digest));
                start = i + 1;
                ended = 1;
                break;
            }
            if (mode != QUOTED && byte == '\r') {
                if (i + 1 < count && bytes[i + 1] == '\n') {
                    digest = row_end(field_end(digest));
                    start = i + 2;
                    ended = 1;
                    break;
                }
                return 0 - 30000 - raw;
            }

            if (raw == CAPACITY)
                return 0 - 10000 - CAPACITY;

            if (mode == FIELD_START) {
                if (byte == ',') {
                    digest = field_end(digest);
                } else if (byte == '"') {
                    mode = QUOTED;
                } else {
                    digest = decoded_byte(digest, byte);
                    mode = UNQUOTED;
                }
                ++raw;
                ++i;
            } else if (mode == UNQUOTED) {
                if (byte == ',') {
                    digest = field_end(digest);
                    mode = FIELD_START;
                } else if (byte == '"') {
                    return 0 - 30000 - raw;
                } else {
                    digest = decoded_byte(digest, byte);
                }
                ++raw;
                ++i;
            } else if (mode == QUOTED) {
                if (byte != '"') {
                    digest = decoded_byte(digest, byte);
                    ++raw;
                    ++i;
                } else if (i + 1 < count && bytes[i + 1] == '"') {
                    if (raw + 1 == CAPACITY)
                        return 0 - 10000 - CAPACITY;
                    digest = decoded_byte(digest, '"');
                    raw += 2;
                    i += 2;
                } else {
                    mode = AFTER_QUOTE;
                    ++raw;
                    ++i;
                }
            } else {
                if (byte == ',') {
                    digest = field_end(digest);
                    mode = FIELD_START;
                } else {
                    return 0 - 30000 - raw;
                }
                ++raw;
                ++i;
            }
        }

        if (ended) {
            if (start == count)
                return failed ? 0 - 20000 - EIO * 100 : digest;
            continue;
        }

        if (failed)
            return 0 - 20000 - EIO * 100 - raw;
        if (mode == QUOTED)
            return 0 - 40000 - raw;
        if (raw == 0)
            return digest;

        return row_end(field_end(digest));
    }
}

static void check_native(const uint8_t *bytes, int count, int32_t expected)
{
    int fds[2];
    CHECK(pipe(fds) == 0 && fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(write(fds[1], bytes, (size_t)count) == count && close(fds[1]) == 0);

    int32_t slot = fds[0];
    struct csv_stream_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = csv_stream(&slot, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    if (out.value != expected) fprintf(stderr, "native input [%.*s] expected %d got %d\n", count, bytes, expected, out.value);
    CHECK(status == CSV_STREAM_OK && slot == -1 && out.value == expected &&
          !out.detail && !out.cleanup);
}

static void check_replay(const uint8_t *bytes, int count, int failed, uint64_t cuts)
{
    struct csv_stream_replay_plan plan = {0};
    struct csv_stream_replay_result out = {0};
    int at = 0;

    CHECK(count >= 0 && count < CSV_STREAM_REPLAY_MAX_EVENTS);
    for (int i = 0; i < count; ++i) {
        plan.events[plan.count++] = (struct csv_stream_replay_event){at, 0, READ, bytes[i]};
        if (i + 1 < count && (cuts & (UINT64_C(1) << i)))
            ++at;
    }
    plan.events[plan.count++] = (struct csv_stream_replay_event){at, 0, failed ? FAULT : END, failed ? EIO : 0};

    int32_t expected = reference(bytes, count, failed);
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = csv_stream_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    if (out.value != expected) fprintf(stderr, "replay input [%.*s] expected %d got %d\n", count, bytes, expected, out.value);
    CHECK(status == CSV_STREAM_REPLAY_OK && !out.detail && !out.cleanup && out.value == expected);
    CHECK(plan.closed == 1);
    if (expected >= 0)
        CHECK(plan.consumed == (UINT64_C(1) << plan.count) - 1);
}

static void check_input(const uint8_t *bytes, int count, int all_partitions)
{
    int32_t expected = reference(bytes, count, 0);
    check_native(bytes, count, expected);

    if (all_partitions) {
        uint64_t partitions = count ? UINT64_C(1) << (count - 1) : 1;
        for (uint64_t cuts = 0; cuts < partitions; ++cuts)
            check_replay(bytes, count, 0, cuts);
        return;
    }

    check_replay(bytes, count, 0, 0);
    for (int gap = 0; gap + 1 < count; ++gap)
        check_replay(bytes, count, 0, UINT64_C(1) << gap);
}

#define CASE(text, all) check_input((const uint8_t *)(text), (int)sizeof(text) - 1, all)
#define ERROR_CASE(text) CASE(text, 1)

int main(void)
{
    alarm(20);
    static const uint8_t alphabet[] = {'A', '"', ',', '\r', '\n'};
    uint8_t input[4];
    int n = 1;
    for (int len = 1; len <= 4; ++len) {
        n *= 5;
        for (int seq = 0; seq < n; ++seq) {
            int value = seq;
            for (int k = 0; k < len; ++k, value /= 5)
                input[k] = alphabet[value % 5];
            check_input(input, len, 1);
        }
    }
    CASE("", 1);
    CASE("\"A\r\nB\"", 1);
    CASE("\"\"\"\"", 1);
    CASE("\"A\"\"\"\"B\"", 1);
    CASE("A", 1);
    CASE("\n", 1);
    CASE(",", 1);
    CASE("A,", 1);
    CASE("A,\n", 1);
    CASE("A,B\r\nA\n", 1);
    CASE("\"A,B\"\r\n", 1);
    CASE("\"A\"\"B\"", 1);

    /* Exercise each longer refill boundary around CSV syntax and quoted
     * line breaks, with representative multi-cut partitions below. */
    static const uint8_t multiline[] = "A,\"B\rA\nB\"\n";
    check_input(multiline, (int)sizeof(multiline) - 1, 0);
    check_replay(multiline, (int)sizeof(multiline) - 1, 0,
                 (UINT64_C(1) << 2) | (UINT64_C(1) << 3) | (UINT64_C(1) << 6));
    static const uint8_t escaped[] = "\"A\"\"B\",A";
    check_input(escaped, (int)sizeof(escaped) - 1, 0);
    check_replay(escaped, (int)sizeof(escaped) - 1, 0,
                 (UINT64_C(1) << 2) | (UINT64_C(1) << 3) | (UINT64_C(1) << 6));

    ERROR_CASE("A\"B");
    ERROR_CASE("\"A\"x");
    ERROR_CASE("A\rB");
    ERROR_CASE("\"A");
    ERROR_CASE("\"A\r\nB");

    static const uint8_t partial[] = "A,\"B";
    check_replay(partial, (int)sizeof(partial) - 1, 1, 0);
    static const uint8_t completed[] = "A,B\r\n";
    check_replay(completed, (int)sizeof(completed) - 1, 1, 0);
    return 0;
}
