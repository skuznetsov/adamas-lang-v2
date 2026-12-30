#define _DARWIN_C_SOURCE
#include "host_export.h"
#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "shared_decoder:%d: %s\n", __LINE__, #test); \
        _exit(1); \
    } \
} while (0)

static int32_t oracle_word(const uint8_t *bytes, uint64_t length,
                           int32_t offset, int32_t field)
{
    uint64_t position;
    if (offset < 0)
        return -4;
    position = (uint64_t)(uint32_t)offset;
    if (position > length || length - position < 2)
        return field == 0 ? -1 : -2;
    return (int32_t)(((uint32_t)bytes[position] << 8) | bytes[position + 1]);
}

static int32_t call_host(const uint8_t *bytes, uint64_t length,
                         int32_t offset, int32_t field,
                         struct host_word_result *out)
{
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int32_t status = host_word(bytes, length, offset, field, out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    return status;
}

static void host_value(const uint8_t *bytes, uint64_t length,
                       int32_t offset, int32_t field, int32_t expected)
{
    struct host_word_result out = {0x12345678, 91, 92};
    CHECK(call_host(bytes, length, offset, field, &out) == HOST_WORD_OK);
    CHECK(out.value == expected && out.detail == 0 && out.cleanup == 0);
}

static void host_case(const uint8_t *bytes, uint64_t length,
                      int32_t offset, int32_t field)
{
    host_value(bytes, length, offset, field,
               oracle_word(bytes, length, offset, field));
}

static void host_invalid_no_write(const uint8_t *bytes, uint64_t length,
                                  struct host_word_result *out)
{
    struct host_word_result before = *out;
    CHECK(call_host(bytes, length, 0, 0, out) == HOST_WORD_INVALID_ARGUMENT);
    CHECK(memcmp(out, &before, sizeof(before)) == 0);
}

static void check_host_invalid_ranges(void)
{
    static const uint8_t bytes[] = {19, 0x80, 0xff};
    struct host_word_result out = {101, 102, 103};
    union {
        struct host_word_result aligned;
        uint8_t bytes[sizeof(struct host_word_result) + 8];
    } misaligned;
    union {
        struct host_word_result aligned;
        uint8_t bytes[32];
    } overlap;
    uint8_t overlap_before[sizeof(overlap.bytes)];
    uintptr_t highest_aligned;

    CHECK(HOST_WORD_INVALID_ARGUMENT != HOST_WORD_INVALID);
    CHECK(call_host(bytes, sizeof(bytes), 0, 0, &out) == HOST_WORD_OK);
    CHECK(out.value == 0x1380);
    host_invalid_no_write(bytes, (uint64_t)INT32_MAX + 1, &out);
    host_invalid_no_write(NULL, 1, &out);
    host_invalid_no_write(bytes, UINT64_C(1) << 32, &out);
    host_invalid_no_write(bytes, UINT64_MAX, &out);
    host_invalid_no_write((const uint8_t *)(uintptr_t)(UINTPTR_MAX - 1), 4, &out);
    CHECK(call_host(bytes, sizeof(bytes), 0, 0, NULL) == HOST_WORD_INVALID_ARGUMENT);

    memset(&misaligned, 0xa5, sizeof(misaligned));
    uint8_t misaligned_before[sizeof(misaligned.bytes)];
    memcpy(misaligned_before, misaligned.bytes, sizeof(misaligned.bytes));
    CHECK(call_host(bytes, sizeof(bytes), 0, 0,
                    (struct host_word_result *)(void *)(misaligned.bytes + 1)) == HOST_WORD_INVALID_ARGUMENT);
    CHECK(memcmp(misaligned.bytes, misaligned_before, sizeof(misaligned.bytes)) == 0);

    memset(&overlap, 0x5a, sizeof(overlap));
    memcpy(overlap_before, overlap.bytes, sizeof(overlap.bytes));
    CHECK(call_host(overlap.bytes, sizeof(overlap.bytes), 0, 0,
                    (struct host_word_result *)(void *)(overlap.bytes + sizeof(int32_t))) == HOST_WORD_INVALID_ARGUMENT);
    CHECK(memcmp(overlap.bytes, overlap_before, sizeof(overlap.bytes)) == 0);

    highest_aligned = UINTPTR_MAX - (UINTPTR_MAX % _Alignof(struct host_word_result));
    CHECK(call_host(bytes, sizeof(bytes), 0, 0,
                    (struct host_word_result *)(uintptr_t)highest_aligned) == HOST_WORD_INVALID_ARGUMENT);
}

static void check_host_unaligned_and_guarded(void)
{
    _Alignas(struct host_word_result) uint8_t storage[16];
    uint8_t *unaligned = storage + 1;
    static const uint8_t data[] = {0x31, 0x72, 0x83, 0x94, 0x12, 0x34};

    storage[0] = 19;
    memcpy(unaligned, data, sizeof(data));
    host_value(unaligned, sizeof(data), 4, 0, 0x1234);
    for (int32_t word = 0; word <= UINT16_MAX; ++word) {
        unaligned[0] = (uint8_t)(word >> 8);
        unaligned[1] = (uint8_t)word;
        host_value(unaligned, 2, 0, word & 1, word);
        host_value(storage, 3, 1, word & 1, word);
    }

    long page_size = sysconf(_SC_PAGESIZE);
    CHECK(page_size > 0);
    size_t page = (size_t)page_size;
    uint8_t *region = mmap(NULL, page * 2, PROT_READ | PROT_WRITE,
                           MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(region != MAP_FAILED);
    CHECK(mprotect(region + page, page, PROT_NONE) == 0);
    uint8_t *guard_end = region + page - 2;
    guard_end[0] = 0xab;
    guard_end[1] = 0xcd;
    host_value(guard_end, 2, 0, 0, 0xabcd);
    host_value(guard_end + 1, 1, 0, 1, -2);
    host_value(guard_end + 2, 0, 0, 0, -1);
    CHECK(munmap(region, page * 2) == 0);

    /* A bulk copy or speculative scan of the preceding pages must fault. */
    size_t extent = (size_t)INT32_MAX + 1;
    CHECK(extent % page == 0);
    region = mmap(NULL, extent, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(region != MAP_FAILED);
    CHECK(mprotect(region + (extent - page), page, PROT_READ | PROT_WRITE) == 0);
    region[INT32_MAX - 2] = 0xfe;
    region[INT32_MAX - 1] = 0xdc;
    host_value(region, INT32_MAX, INT32_MAX - 2, 0, 0xfedc);
    host_value(region, INT32_MAX, INT32_MAX - 1, 0, -1);
    host_value(region, INT32_MAX, INT32_MAX, 1, -2);
    CHECK(munmap(region, extent) == 0);
}

static void check_host(void)
{
    static const int32_t offsets[] = {INT32_MIN, -1, 0, 1, 2, 3, INT32_MAX};
    const uint8_t initial[] = {19, 0x80, 0xff};

    for (uint64_t length = 0; length <= sizeof(initial); ++length) {
        for (unsigned i = 0; i < sizeof(offsets) / sizeof(offsets[0]); ++i) {
            for (int32_t field = 0; field <= 1; ++field)
                host_case(initial, length, offsets[i], field);
        }
    }
    host_case(NULL, 0, 0, 0);
    host_case(NULL, 0, 0, 1);
    check_host_invalid_ranges();
    check_host_unaligned_and_guarded();
}

static void native_call(int32_t *slot, int32_t offset, int32_t field,
                        int32_t expected)
{
    struct stream_word_result out = {0x12345678, 91, 92};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int32_t status = stream_word(slot, offset, field, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == STREAM_WORD_OK && *slot == -1);
    CHECK(out.value == expected && out.detail == 0 && out.cleanup == 0);
}

static void native_case(const uint8_t *bytes, int32_t length,
                        int32_t offset, int32_t field)
{
    int pipe_fd[2];
    int32_t slot;

    CHECK(pipe(pipe_fd) == 0);
    int flags = fcntl(pipe_fd[0], F_GETFL);
    CHECK(flags >= 0 && fcntl(pipe_fd[0], F_SETFL, flags | O_NONBLOCK) == 0);
    if (length != 0)
        CHECK(write(pipe_fd[1], bytes, (size_t)length) == length);
    CHECK(close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];
    native_call(&slot, offset, field,
                oracle_word(bytes, (uint64_t)length, offset, field));
    CHECK(fcntl(pipe_fd[0], F_GETFD) == -1 && errno == EBADF);
}

static int wait_until_drained(int read_fd)
{
    const struct timespec pause = {0, 1000000};
    for (int i = 0; i < 3000; ++i) {
        int available = -1;
        if (ioctl(read_fd, FIONREAD, &available) < 0)
            return 0;
        if (available == 0)
            return 1;
        (void)nanosleep(&pause, NULL);
    }
    return 0;
}

static void partition_writer(int read_fd, int write_fd,
                             const uint8_t bytes[3], unsigned split_mask)
{
    int begin = 0;
    while (begin < 3) {
        int end = begin + 1;
        while (end < 3 && (split_mask & (1u << (end - 1))) == 0)
            ++end;
        ssize_t count = write(write_fd, bytes + begin, (size_t)(end - begin));
        if (count != end - begin)
            _exit(2);
        if (end < 3 && !wait_until_drained(read_fd))
            _exit(3);
        begin = end;
    }
    (void)close(read_fd);
    (void)close(write_fd);
    _exit(0);
}

static void native_partition_case(const uint8_t bytes[3], int32_t offset,
                                  int32_t field, unsigned split_mask)
{
    int pipe_fd[2];
    int32_t slot;
    pid_t writer;
    int child_status;

    CHECK(pipe(pipe_fd) == 0);
    int flags = fcntl(pipe_fd[0], F_GETFL);
    CHECK(flags >= 0 && fcntl(pipe_fd[0], F_SETFL, flags | O_NONBLOCK) == 0);
    writer = fork();
    CHECK(writer >= 0);
    if (writer == 0)
        partition_writer(pipe_fd[0], pipe_fd[1], bytes, split_mask);
    CHECK(close(pipe_fd[1]) == 0);
    slot = pipe_fd[0];
    native_call(&slot, offset, field, oracle_word(bytes, 3, offset, field));
    CHECK(waitpid(writer, &child_status, 0) == writer);
    CHECK(WIFEXITED(child_status) && WEXITSTATUS(child_status) == 0);
}

static void replay_value(const uint8_t *bytes, int32_t length,
                         int32_t offset, int32_t field, unsigned split_mask,
                         int32_t expected)
{
    struct stream_word_replay_plan plan = {0};
    struct stream_word_replay_result out = {0x12345678, 91, 92};
    int32_t at_ms = 0;
    int32_t count = 0;

    for (int32_t i = 0; i < length; ++i) {
        if (i > 0 && (split_mask & (1u << (i - 1))) != 0)
            ++at_ms;
        plan.events[count++] = (struct stream_word_replay_event){
            at_ms, 0, STREAM_WORD_REPLAY_READ, bytes[i]
        };
    }
    if (length < 3) {
        plan.events[count++] = (struct stream_word_replay_event){
            at_ms, 0, STREAM_WORD_REPLAY_EOF, 0
        };
    }
    plan.count = count;

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int32_t status = stream_word_replay(offset, field, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == STREAM_WORD_REPLAY_OK);
    CHECK(out.value == expected && out.detail == 0 && out.cleanup == 0);
    CHECK(plan.consumed == ((UINT64_C(1) << count) - 1));
    CHECK(plan.closed == UINT64_C(1) && plan.elapsed_ms == (uint64_t)at_ms);
}

static void replay_case(const uint8_t *bytes, int32_t length,
                        int32_t offset, int32_t field, unsigned split_mask)
{
    replay_value(bytes, length, offset, field, split_mask,
                 oracle_word(bytes, (uint64_t)length, offset, field));
}

static void check_stream_matrix(void)
{
    static const int32_t offsets[] = {INT32_MIN, -1, 0, 1, 2, 3, INT32_MAX};
    const uint8_t initial[] = {19, 0x80, 0xff};

    for (int32_t length = 0; length <= 3; ++length) {
        for (unsigned i = 0; i < sizeof(offsets) / sizeof(offsets[0]); ++i) {
            for (int32_t field = 0; field <= 1; ++field) {
                native_case(initial, length, offsets[i], field);
                unsigned partitions = length <= 1 ? 1u : 1u << (length - 1);
                for (unsigned split = 0; split < partitions; ++split)
                    replay_case(initial, length, offsets[i], field, split);
            }
        }
    }
}

static void check_word_boundaries(void)
{
    static const uint16_t words[] = {
        0x0000, 0x0001, 0x00ff, 0x0100,
        0x7fff, 0x8000, 0xff00, 0xffff
    };

    for (unsigned i = 0; i < sizeof(words) / sizeof(words[0]); ++i) {
        uint8_t bytes[3] = {19, (uint8_t)(words[i] >> 8), (uint8_t)words[i]};
        for (int32_t field = 0; field <= 1; ++field) {
            host_case(bytes, 3, 0, field);
            host_case(bytes, 3, 1, field);
            native_case(bytes, 3, 0, field);
            native_case(bytes, 3, 1, field);
            for (unsigned split = 0; split < 4; ++split) {
                replay_case(bytes, 3, 0, field, split);
                replay_case(bytes, 3, 1, field, split);
            }
        }
    }
}

static void check_native_partitions(void)
{
    const uint8_t bytes[3] = {19, 0x80, 0xff};
    for (unsigned split = 0; split < 4; ++split) {
        for (int32_t field = 0; field <= 1; ++field) {
            native_partition_case(bytes, 0, field, split);
            native_partition_case(bytes, 1, field, split);
        }
    }
}

static void check_transport_failure(void)
{
    for (int32_t field = 0; field <= 1; ++field) {
        /* A valid, unconnected socket fails on read after admission. */
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        int32_t slot;
        struct stream_word_result native = {0x12345678, 91, 92};
        struct stream_word_replay_plan plan = {0};
        struct stream_word_replay_result replay = {0x12345678, 91, 92};

        CHECK(fd >= 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0);
        slot = fd;
        uint64_t allocations = heap_observed_allocations();
        uint64_t releases = heap_observed_releases();
        CHECK(stream_word(&slot, 0, field, &native) == STREAM_WORD_OK);
        CHECK(heap_observed_allocations() == allocations);
        CHECK(heap_observed_releases() == releases);
        CHECK(slot == -1 && native.value == -3 && native.detail == 0 && native.cleanup == 0);

        plan.count = 1;
        plan.events[0] = (struct stream_word_replay_event){
            0, 0, STREAM_WORD_REPLAY_READ_ERROR, EIO
        };
        allocations = heap_observed_allocations();
        releases = heap_observed_releases();
        CHECK(stream_word_replay(0, field, &plan, &replay) == STREAM_WORD_REPLAY_OK);
        CHECK(heap_observed_allocations() == allocations);
        CHECK(heap_observed_releases() == releases);
        CHECK(replay.value == -3 && replay.detail == 0 && replay.cleanup == 0);
        CHECK(plan.consumed == UINT64_C(1) && plan.closed == UINT64_C(1));
    }
}

int main(void)
{
    alarm(30);
    check_host();
    check_stream_matrix();
    check_word_boundaries();
    check_native_partitions();
    check_transport_failure();
    return 0;
}
