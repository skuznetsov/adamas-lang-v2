#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/uio.h>
#include <unistd.h>

extern uint64_t owned_heap_live(void);
extern uint64_t owned_heap_allocations(void);
extern uint64_t owned_heap_releases(void);
extern uint64_t owned_heap_failures(void);
extern void owned_heap_fail_request(int32_t size);
extern void owned_heap_clear_failure(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "owned_io:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static int controlled_fd = -1;
static int reads_before_error = -1;
static int controlled_errno;
static size_t read_chunk;

/* Runtime reads use libc in the allocating build. Limit each controlled call
 * so exact reads exercise repeat/suspend/resume with stable short partitions. */
static ssize_t raw_read(int fd, void *bytes, size_t size)
{
    struct iovec item = {bytes, size};
    return readv(fd, &item, 1);
}

ssize_t read(int fd, void *bytes, size_t size)
{
    size_t limit = size;
    if (fd != controlled_fd)
        return raw_read(fd, bytes, size);
    if (reads_before_error == 0) {
        reads_before_error = -1;
        errno = controlled_errno;
        return -1;
    }
    if (reads_before_error > 0)
        --reads_before_error;
    if (read_chunk && limit > read_chunk)
        limit = read_chunk;
    return raw_read(fd, bytes, limit);
}

struct observed {
    int32_t value;
    int unread;
    size_t output_size;
    unsigned char output[6000];
    uint64_t allocations;
    uint64_t releases;
    uint64_t failures;
};

static void invoke(struct observed *seen, int32_t n, int32_t mode,
                   const unsigned char *input, size_t input_size, size_t chunk,
                   int error_after_reads, int error_code, int fail_allocation,
                   int broken_sink)
{
    int source[2], output[2], monitor;
    int32_t feed, sink;
    struct forward_result result = {-99, -99, -99};
    uint64_t live_before, allocations_before, releases_before, failures_before;

    memset(seen, 0, sizeof(*seen));
    CHECK(pipe(source) == 0 && pipe(output) == 0);
    CHECK(fcntl(source[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(fcntl(output[1], F_SETFL, O_NONBLOCK) == 0);
    if (input_size)
        CHECK(write(source[1], input, input_size) == (ssize_t)input_size);
    CHECK(close(source[1]) == 0);
    monitor = dup(source[0]);
    CHECK(monitor >= 0);
    if (broken_sink) {
        CHECK(close(output[0]) == 0);
        output[0] = -1;
    }

    controlled_fd = source[0];
    reads_before_error = error_after_reads;
    controlled_errno = error_code;
    read_chunk = chunk;
    if (fail_allocation)
        owned_heap_fail_request(fail_allocation);
    live_before = owned_heap_live();
    allocations_before = owned_heap_allocations();
    releases_before = owned_heap_releases();
    failures_before = owned_heap_failures();
    feed = source[0];
    sink = output[1];
    CHECK(forward(&feed, &sink, n, mode, &result) == FORWARD_OK);
    controlled_fd = -1;
    reads_before_error = -1;
    owned_heap_clear_failure();

    CHECK(feed == -1 && sink == -1);
    CHECK(result.detail == 0 && result.cleanup == 0);
    CHECK(owned_heap_live() == live_before);
    seen->value = result.value;
    seen->allocations = owned_heap_allocations() - allocations_before;
    seen->releases = owned_heap_releases() - releases_before;
    seen->failures = owned_heap_failures() - failures_before;
    CHECK(ioctl(monitor, FIONREAD, &seen->unread) == 0);

    if (output[0] >= 0) {
        ssize_t got;
        while ((got = read(output[0], seen->output + seen->output_size,
                           sizeof(seen->output) - seen->output_size)) > 0) {
            seen->output_size += (size_t)got;
            CHECK(seen->output_size < sizeof(seen->output));
        }
        CHECK(got == 0);
        CHECK(close(output[0]) == 0);
    }
    CHECK(close(monitor) == 0);
}

static void expect_output(const struct observed *seen, const unsigned char *bytes, size_t size)
{
    CHECK(seen->output_size == size);
    CHECK(!memcmp(seen->output, bytes, size));
}

static void expect_owned_value(const struct observed *seen, int32_t requested,
                               size_t actual, const unsigned char *bytes)
{
    int32_t capacity = seen->value / 65536;
    int32_t edge = seen->value % 65536;
    int32_t expected_edge = actual ? bytes[0] * 256 + bytes[actual - 1] : 0;
    CHECK(capacity >= requested && capacity > 0);
    CHECK(edge == expected_edge);
}

int main(void)
{
    static const unsigned char bytes[] = {0x80, 0xff, 0x01, 0x7f, 0x42, 0xa5};
    static unsigned char large[5001];
    struct observed seen;

    alarm(12);
    CHECK(signal(SIGPIPE, SIG_IGN) != SIG_ERR);

    /* Exact owned bytes match the reference payload across a deterministic
     * 2-byte partition, and the sixth byte remains unread. */
    invoke(&seen, 5, 0, bytes, sizeof(bytes), 2, -1, 0, 0, 0);
    expect_owned_value(&seen, 5, 5, bytes);
    expect_output(&seen, bytes, 5);
    CHECK(seen.unread == 1);
    CHECK(seen.allocations == 1 && seen.releases == 1 && seen.failures == 0);

    /* Prefix read returns the first short partition and does not overread. */
    invoke(&seen, 5, 1, bytes, sizeof(bytes), 2, -1, 0, 0, 0);
    expect_owned_value(&seen, 5, 2, bytes);
    expect_output(&seen, bytes, 2);
    CHECK(seen.unread == 4);

    /* Positive-size read at EOF succeeds with an empty owned buffer. */
    invoke(&seen, 7, 1, NULL, 0, 0, -1, 0, 0, 0);
    expect_owned_value(&seen, 7, 0, bytes);
    expect_output(&seen, bytes, 0);
    CHECK(seen.unread == 0);

    /* Exact EOF and a short exact read retain their distinct typed results. */
    invoke(&seen, 7, 0, NULL, 0, 0, -1, 0, 0, 0);
    CHECK(seen.value == -3000 && seen.unread == 0 && seen.output_size == 0);
    CHECK(seen.allocations == 1 && seen.releases == 1 && seen.failures == 0);
    invoke(&seen, 5, 0, bytes, 3, 2, -1, 0, 0, 0);
    CHECK(seen.value == -4000 + 3 && seen.unread == 0 && seen.output_size == 0);
    CHECK(seen.allocations == 2 && seen.releases == 2 && seen.failures == 0);

    /* The constructor uses a direct AllocationError rather than a union. */
    invoke(&seen, 0, 2, bytes, sizeof(bytes), 2, -1, 0, 0, 0);
    CHECK(seen.value == -1000 && seen.unread == (int)sizeof(bytes));
    CHECK(!seen.allocations && !seen.releases && !seen.failures);
    invoke(&seen, 37, 2, bytes, sizeof(bytes), 2, -1, 0, 37, 0);
    CHECK(seen.value == -2000 + 37 && seen.unread == (int)sizeof(bytes));
    CHECK(!seen.allocations && !seen.releases && seen.failures == 1);

    /* Both wrappers reject invalid sizes before reading or allocating. */
    invoke(&seen, -7, 0, bytes, sizeof(bytes), 2, -1, 0, 0, 0);
    CHECK(seen.value == -1007 && seen.unread == (int)sizeof(bytes));
    CHECK(seen.allocations == 0 && seen.releases == 0 && seen.failures == 0);
    invoke(&seen, -9, 1, bytes, sizeof(bytes), 2, -1, 0, 0, 0);
    CHECK(seen.value == -1009 && seen.unread == (int)sizeof(bytes));

    /* OOM is matched to the requested capacity and does not consume input. */
    invoke(&seen, 9, 0, bytes, sizeof(bytes), 2, -1, 0, 9, 0);
    CHECK(seen.value == -2000 + 9 && seen.unread == (int)sizeof(bytes));
    CHECK(seen.allocations == 0 && seen.releases == 0 && seen.failures == 1);
    invoke(&seen, 11, 1, bytes, sizeof(bytes), 2, -1, 0, 11, 0);
    CHECK(seen.value == -2000 + 11 && seen.unread == (int)sizeof(bytes));
    CHECK(seen.allocations == 0 && seen.releases == 0 && seen.failures == 1);

    /* Read failures carry errno; exact failure also carries the acquired prefix. */
    invoke(&seen, 5, 1, bytes, sizeof(bytes), 2, 0, EIO, 0, 0);
    CHECK(seen.value == -5000 + EIO * 100 && seen.unread == (int)sizeof(bytes));
    invoke(&seen, 5, 0, bytes, sizeof(bytes), 2, 1, EIO, 0, 0);
    CHECK(seen.value == -5000 + EIO * 100 + 2 && seen.unread == (int)sizeof(bytes) - 2);

    /* A failed output write reports WriteError and releases the moved owner. */
    invoke(&seen, 5, 0, bytes, 5, 2, -1, 0, 0, 1);
    CHECK(seen.value == EPIPE * 10000 && seen.unread == 0 && seen.output_size == 0);
    CHECK(seen.allocations == 1 && seen.releases == 1 && seen.failures == 0);

    /* Allocating reads are not limited by the 4096-byte borrowed buffer cap. */
    for (size_t i = 0; i < sizeof(large); ++i)
        large[i] = (unsigned char)(i * 73 + 19);
    invoke(&seen, (int32_t)sizeof(large), 0, large, sizeof(large), 257, -1, 0, 0, 0);
    expect_owned_value(&seen, (int32_t)sizeof(large), sizeof(large), large);
    expect_output(&seen, large, sizeof(large));
    CHECK(seen.value / 65536 > 4096 && seen.unread == 0);
    return 0;
}
