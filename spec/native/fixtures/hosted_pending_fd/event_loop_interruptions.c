/* Interpose poll, read and the monotonic clock in this executable. The
 * descriptors and their ownership are real. Only readiness and I/O outcomes
 * are scripted, so every interruption has a deterministic time and offset. */
#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "line %d: %s\n", __LINE__, #expr); _exit(1); \
} } while (0)

enum { SENTINEL = -987654321, MAX_READERS = 2 };
struct poll_step {
    int timeout;
    unsigned active;
    short events[MAX_READERS];
    int error;
    uint64_t elapsed;
};
struct read_step {
    size_t length;
    ssize_t result;
    int error;
    unsigned char bytes[2];
};
struct reader {
    int fd;
    const struct read_step *steps;
    size_t count, next;
    unsigned char *base;
    int reads;
};

static struct reader readers[MAX_READERS];
static struct pump_task *tasks;
static const struct poll_step *polls;
static size_t poll_count, next_poll;
static int reader_count, round_open, expected_reads[MAX_READERS];
static uint64_t now_ns;
static int fail_clock;
static int preflight_calls, preflight_interruptions, preflight_error, preflight_nval;

uint64_t clock_gettime_nsec_np(clockid_t clock_id)
{
    CHECK(clock_id == CLOCK_MONOTONIC);
    if (fail_clock > 0 && --fail_clock == 0) {
        errno = EINVAL;
        return 0;
    }
    return now_ns;
}

static void finish_round(void)
{
    if (!round_open) return;
    for (int i = 0; i < reader_count; ++i) {
        CHECK(readers[i].reads == expected_reads[i]);
        readers[i].reads = 0;
    }
    round_open = 0;
}

int poll(struct pollfd *fds, nfds_t count, int timeout)
{
    /* Fresh descriptors are checked as a batch before ownership changes.
     * This separate zero-time probe must not consume a runtime poll step. */
    int fresh = 0;
    CHECK(count == (nfds_t)reader_count);
    for (int i = 0; i < reader_count; ++i)
        if (tasks[i].slot >= 0 && tasks[i].status == 0) fresh = 1;
    if (fresh) {
        CHECK(timeout == 0);
        for (int i = 0; i < reader_count; ++i) {
            if (tasks[i].slot >= 0 && tasks[i].status == 0)
                CHECK(fds[i].fd == tasks[i].slot && (fds[i].events & POLLIN));
            else
                CHECK(fds[i].fd == -1);
        }
        ++preflight_calls;
        if (preflight_interruptions > 0) {
            --preflight_interruptions;
            errno = EINTR;
            return -1;
        }
        if (preflight_error) {
            errno = preflight_error;
            return -1;
        }
        if (preflight_nval) {
            fds[0].revents = POLLNVAL;
            return 1;
        }
        for (int i = 0; i < reader_count; ++i) fds[i].revents = 0;
        return 0;
    }
    finish_round();
    CHECK(next_poll < poll_count && count == (nfds_t)reader_count);
    const struct poll_step *step = &polls[next_poll++];
    CHECK(timeout == step->timeout);
    now_ns += step->elapsed;
    int ready = 0;
    for (int i = 0; i < reader_count; ++i) {
        CHECK(tasks[i].slot == -1);
        int active = (step->active & (1u << i)) != 0;
        CHECK(fds[i].fd == (active ? readers[i].fd : -1));
        if (active) CHECK(fds[i].events & POLLIN);
        CHECK(active || !step->events[i]);
        fds[i].revents = step->events[i];
        if (fds[i].revents & POLLNVAL) {
            /* The invalidated number has already been reused when poll
             * returns. Neither dispatch nor cancellation may touch it. */
            CHECK(i == 0 && reader_count == 2);
            CHECK(dup2(readers[1].fd, readers[0].fd) == readers[0].fd);
        }
        if (fds[i].revents) ++ready;
        expected_reads[i] = !step->error &&
            !(fds[i].revents & POLLNVAL) &&
            (fds[i].revents & (POLLIN | POLLHUP | POLLERR)) != 0;
    }
    round_open = 1;
    if (step->error) {
        errno = step->error;
        return -1;
    }
    return ready;
}

ssize_t read(int fd, void *buffer, size_t length)
{
    CHECK(round_open);
    int i = 0;
    while (i < reader_count && readers[i].fd != fd) ++i;
    CHECK(i < reader_count);
    struct reader *reader = &readers[i];
    CHECK(expected_reads[i] && ++reader->reads == 1);
    CHECK(reader->next < reader->count);
    const struct read_step *step = &reader->steps[reader->next++];
    CHECK(length == step->length);
    if (length == 2) reader->base = buffer;
    else CHECK(length == 1 && reader->base && buffer == reader->base + 1);
    if (step->error) {
        errno = step->error;
        return -1;
    }
    CHECK(step->result >= 0 && (size_t)step->result <= length);
    for (ssize_t j = 0; j < step->result; ++j)
        ((unsigned char *)buffer)[j] = step->bytes[j];
    return step->result;
}

static void setup(struct pump_task *batch, int count,
                  const struct poll_step *steps, size_t n)
{
    tasks = batch;
    reader_count = count;
    polls = steps;
    poll_count = n;
    next_poll = 0;
    round_open = 0;
    preflight_calls = preflight_interruptions = preflight_error = preflight_nval = 0;
    now_ns = UINT64_C(1000000000);
    for (int i = 0; i < count; ++i) {
        batch[i] = (struct pump_task){0};
        int fd = open("/dev/null", O_RDONLY | O_NONBLOCK);
        CHECK(fd > STDERR_FILENO);
        readers[i] = (struct reader){.fd = fd};
        batch[i].slot = fd;
        batch[i].result = SENTINEL;
    }
}

static void script(int i, const struct read_step *steps, size_t n)
{
    readers[i].steps = steps;
    readers[i].count = n;
}

static void check_script(void)
{
    finish_round();
    CHECK(next_poll == poll_count);
    for (int i = 0; i < reader_count; ++i)
        CHECK(readers[i].next == readers[i].count);
}

static void pending(struct pump_task *task, int i)
{
    CHECK(task->slot == -1 && task->status == PUMP_PENDING);
    CHECK(task->result == SENTINEL && fcntl(readers[i].fd, F_GETFD) >= 0);
}

static void done(struct pump_task *task, int i, int32_t result)
{
    CHECK(task->slot == -1 && task->status == PUMP_DONE && task->result == result);
    CHECK(fcntl(readers[i].fd, F_GETFD) == -1 && errno == EBADF);
}

static void deadline_and_prefix(void)
{
    /* Ten milliseconds total. Time spent on a ready round and both EINTR
     * returns reduces the next poll's timeout, rounded up to milliseconds. */
    static const struct poll_step waits[] = {
        {10, 1, {POLLIN}, 0, 2000000},
        { 8, 1, {0}, EINTR, 2500000},
        { 6, 1, {0}, EINTR, 2500000},
        { 3, 1, {0}, 0, 3000000},
        { 0, 1, {POLLIN}, 0, 0},
        { 0, 1, {POLLIN}, 0, 0},
        { 0, 1, {POLLIN}, 0, 0},
        { 0, 1, {POLLIN}, 0, 0},
        { 0, 1, {POLLHUP}, 0, 0},
    };
    static const struct read_step reads[] = {
        {2, 1, 0, {0x81}},
        {1, -1, EINTR, {0}},
        {1, -1, EAGAIN, {0}},
        {1, 1, 0, {0x02}},
        {2, 2, 0, {0x03, 0x04}},
        {2, 0, 0, {0}},
    };
    struct pump_task batch[1];
    setup(batch, 1, waits, sizeof(waits) / sizeof(*waits));
    script(0, reads, sizeof(reads) / sizeof(*reads));

    CHECK(pump_run(batch, 1, 10) == PUMP_PENDING);
    pending(batch, 0);
    CHECK(next_poll == 4 && readers[0].next == 1);
    /* Each zero-timeout call gets one attempt, including EINTR/EAGAIN. */
    for (size_t i = 2; i <= 5; ++i) {
        CHECK(pump_run(batch, 1, 0) == PUMP_PENDING);
        pending(batch, 0);
        CHECK(readers[0].next == i);
    }
    CHECK(pump_run(batch, 1, 0) == PUMP_DONE);
    done(batch, 0, 0x8102 + 0x0304);
    check_script();
}

static void poll_errors(void)
{
    static const struct poll_step waits[] = {
        {0, 1, {0}, EINTR, 0},
        {-1, 1, {0}, EIO, 0},
        {-1, 1, {0}, EINTR, 0},
        {-1, 1, {POLLIN}, 0, 0},
        {-1, 1, {POLLERR}, 0, 0},
    };
    static const struct read_step reads[] = {
        {2, 1, 0, {0x42}},
        {1, -1, EIO, {0}},
    };
    struct pump_task batch[1];
    setup(batch, 1, waits, sizeof(waits) / sizeof(*waits));
    script(0, reads, sizeof(reads) / sizeof(*reads));

    CHECK(pump_run(batch, 1, 0) == PUMP_PENDING);
    pending(batch, 0);
    CHECK(pump_run(batch, 1, -1) == PUMP_POLL_FAILED && errno == EIO);
    pending(batch, 0);
    CHECK(pump_run(batch, 1, -1) == PUMP_DONE);
    done(batch, 0, -1000 - EIO * 10 - 1);
    check_script();
}

static void preflight_errors(void)
{
    static const struct poll_step waits[] = {
        {0, 1, {0}, 0, 0},
        {0, 1, {0}, 0, 0},
    };
    struct pump_task batch[1], saved[1];
    setup(batch, 1, waits, 2);
    memcpy(saved, batch, sizeof(batch));
    preflight_error = EIO;
    CHECK(pump_run(batch, 1, 0) == PUMP_POLL_FAILED && errno == EIO);
    CHECK(memcmp(batch, saved, sizeof(batch)) == 0);
    CHECK(fcntl(readers[0].fd, F_GETFD) >= 0 && preflight_calls == 1);
    preflight_error = 0;
    preflight_nval = 1;
    CHECK(pump_run(batch, 1, 0) == PUMP_POLL_FAILED && errno == EBADF);
    CHECK(memcmp(batch, saved, sizeof(batch)) == 0);
    CHECK(fcntl(readers[0].fd, F_GETFD) >= 0 && preflight_calls == 2);
    preflight_nval = 0;
    preflight_interruptions = 2;
    CHECK(pump_run(batch, 1, 0) == PUMP_PENDING);
    pending(batch, 0);
    CHECK(preflight_calls == 5 && next_poll == 1);
    CHECK(pump_run(batch, 1, 0) == PUMP_PENDING);
    pending(batch, 0);
    CHECK(preflight_calls == 5 && next_poll == 2);
    CHECK(pump(&batch[0].state, PUMP_CANCEL, NULL, &batch[0].result) == PUMP_CANCELLED);
    check_script();
}

static void mixed_preflight(void)
{
    static const struct poll_step waits[] = {
        {0, 3, {0, 0}, 0, 0},
        {0, 3, {0, 0}, 0, 0},
    };
    struct pump_task batch[2];
    setup(batch, 2, waits, 2);
    CHECK(pump_run(batch, 2, 0) == PUMP_PENDING && preflight_calls == 1);
    pending(&batch[0], 0);
    pending(&batch[1], 1);
    CHECK(pump(&batch[0].state, PUMP_CANCEL, NULL, &batch[0].result) == PUMP_CANCELLED);
    int fd = open("/dev/null", O_RDONLY | O_NONBLOCK);
    CHECK(fd > STDERR_FILENO);
    readers[0].fd = fd;
    batch[0] = (struct pump_task){0};
    batch[0].slot = fd;
    batch[0].result = SENTINEL;
    /* Only index 0 is probed. Index 1 remains owned throughout. */
    CHECK(pump_run(batch, 2, 0) == PUMP_PENDING && preflight_calls == 2);
    pending(&batch[0], 0);
    pending(&batch[1], 1);
    for (int i = 0; i < 2; ++i)
        CHECK(pump(&batch[i].state, PUMP_CANCEL, NULL, &batch[i].result) == PUMP_CANCELLED);
    check_script();
}

static void clock_errors(void)
{
    const struct poll_step waits[] = {{1, 1, {POLLIN}, 0, 1000000}};
    const struct read_step input[] = {{2, 2, 0, {0, 1}}};
    struct pump_task batch[1];
    setup(batch, 1, waits, 1);
    script(0, input, 1);
    fail_clock = 1;
    CHECK(pump_run(batch, 1, 1) == PUMP_CLOCK_FAILED && errno == EINVAL);
    CHECK(batch[0].slot == readers[0].fd && batch[0].result == SENTINEL);
    fail_clock = 2;
    CHECK(pump_run(batch, 1, 1) == PUMP_CLOCK_FAILED && errno == EINVAL);
    pending(batch, 0);
    /* A ready round exhausts the budget. Do not poll a second time. */
    CHECK(pump_run(batch, 1, 1) == PUMP_PENDING);
    pending(batch, 0);
    check_script();
    CHECK(pump(&batch[0].state, PUMP_CANCEL, NULL, &batch[0].result) == PUMP_CANCELLED);
}

static void invalidated_watch(void)
{
    const struct poll_step waits[] = {
        {-1, 3, {POLLNVAL, POLLIN}, 0, 0},
        {-1, 2, {0, POLLHUP}, 0, 0},
    };
    const struct read_step input[] = {{2, 1, 0, {7}}, {1, 0, 0, {0}}};
    struct pump_task batch[2];
    setup(batch, 2, waits, 2);
    script(1, input, 2);
    CHECK(pump_run(batch, 2, -1) == PUMP_DONE);
    CHECK(batch[0].status == PUMP_DESCRIPTOR_LOST && batch[0].result == EBADF);
    CHECK(pump(&batch[0].state, PUMP_CANCEL, NULL, &batch[0].result) == PUMP_INVALID);
    CHECK(pump_run(batch, 2, -1) == PUMP_DONE);
    CHECK(batch[0].result == EBADF && close(readers[0].fd) == 0);
    done(&batch[1], 1, -201);
    check_script();
}

static void fairness(void)
{
    /* The short reader finishes while the hot reader still has data. The
     * next poll must keep the completed task's index with fd -1. */
    static const struct poll_step waits[] = {
        {-1, 3, {POLLIN, POLLHUP}, 0, 0},
        {-1, 1, {POLLIN, 0}, 0, 0},
        {-1, 1, {POLLIN, 0}, 0, 0},
        {-1, 1, {POLLHUP, 0}, 0, 0},
    };
    static const struct read_step hot[] = {
        {2, 2, 0, {0, 1}}, {2, 2, 0, {0, 2}},
        {2, 2, 0, {0, 3}}, {2, 0, 0, {0}},
    };
    static const struct read_step short_reader[] = {{2, 0, 0, {0}}};
    struct pump_task batch[2];
    setup(batch, 2, waits, sizeof(waits) / sizeof(*waits));
    script(0, hot, sizeof(hot) / sizeof(*hot));
    script(1, short_reader, sizeof(short_reader) / sizeof(*short_reader));
    CHECK(pump_run(batch, 2, -1) == PUMP_DONE);
    done(&batch[0], 0, 6);
    done(&batch[1], 1, 0);
    check_script();
}

int main(void)
{
    alarm(10);
    preflight_errors();
    mixed_preflight();
    deadline_and_prefix();
    poll_errors();
    clock_errors();
    invalidated_watch();
    fairness();
    return 0;
}
