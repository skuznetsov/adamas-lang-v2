#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifdef __cplusplus
#include <type_traits>
static_assert(std::is_same_v<decltype(&pump_run),
    int32_t (*)(struct pump_task *, int32_t, int32_t)>);
#else
_Static_assert(_Generic(&pump_run,
    int32_t (*)(struct pump_task *, int32_t, int32_t): 1, default: 0),
    "expected the event loop ABI");
#endif

enum { SENTINEL = -987654321 };
static volatile sig_atomic_t producer;

static void reap_producer(void)
{
    if (producer > 0) {
        int status;
        pid_t pid = (pid_t)producer;
        (void)kill(pid, SIGKILL);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        producer = 0;
    }
}

static void timeout_handler(int sig)
{
    static const char message[] = "event loop timed out\n";
    (void)sig;
    reap_producer();
    (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(124);
}

static void fail(int line, const char *expression)
{
    fprintf(stderr, "event_loop.c:%d: %s\n", line, expression);
    reap_producer();
    _exit(1);
}

#define CHECK(expr) do { if (!(expr)) fail(__LINE__, #expr); } while (0)

static void nonblocking(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    CHECK(flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0);
}

static void make_pipe(int p[2])
{
    CHECK(pipe(p) == 0);
    nonblocking(p[0]);
}

static void send_bytes(int fd, const unsigned char *bytes, size_t count)
{
    while (count) {
        ssize_t n = write(fd, bytes, count);
        if (n < 0 && errno == EINTR) continue;
        CHECK(n > 0);
        bytes += (size_t)n;
        count -= (size_t)n;
    }
}

static int closed(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) < 0 && errno == EBADF;
}

static void init(struct pump_task *task, int fd)
{
    memset(task, 0, sizeof(*task));
    task->slot = fd;
    task->result = SENTINEL;
}

static void pending(const struct pump_task *task)
{
    CHECK(task->slot == -1 && task->status == PUMP_PENDING && task->result == SENTINEL);
}

static void done(const struct pump_task *task, int32_t slot, int32_t result)
{
    CHECK(task->slot == slot && task->status == PUMP_DONE && task->result == result);
}

static int64_t millis(void)
{
    struct timespec now;
    CHECK(clock_gettime(CLOCK_MONOTONIC, &now) == 0);
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

/* Refusals must leave the entire batch and all descriptor ownership intact. */
static void preflight(void)
{
    int a[2], b[2];
    struct pump_task tasks[2], saved[2];
    make_pipe(a);
    CHECK(pipe(b) == 0); /* Deliberately blocking. */
    init(&tasks[0], a[0]);
    init(&tasks[1], b[0]);
    memcpy(saved, tasks, sizeof(tasks));
    CHECK(pump_run(NULL, 1, 0) == PUMP_INVALID);
    CHECK(pump_run((struct pump_task *)(void *)((char *)tasks + 1), 1, 0) == PUMP_INVALID);
    CHECK(pump_run(tasks, 0, 0) == PUMP_INVALID);
    CHECK(pump_run(tasks, INT32_MIN, 0) == PUMP_INVALID);
    CHECK(pump_run(tasks, PUMP_MAX_TASKS + 1, 0) == PUMP_INVALID);
    CHECK(pump_run(tasks, 2, -2) == PUMP_INVALID);
    CHECK(pump_run(tasks, 2, 0) == PUMP_NOT_NONBLOCKING);
    CHECK(memcmp(tasks, saved, sizeof(tasks)) == 0);
    CHECK(fcntl(a[0], F_GETFD) >= 0 && fcntl(b[0], F_GETFD) >= 0);

    tasks[1].slot = a[0];
    memcpy(saved, tasks, sizeof(tasks));
    CHECK(pump_run(tasks, 2, 0) == PUMP_INVALID);
    CHECK(memcmp(tasks, saved, sizeof(tasks)) == 0);

    nonblocking(b[0]);
    tasks[1].slot = b[0];
    CHECK(pump_run(&tasks[1], 1, 0) == PUMP_PENDING);
    pending(&tasks[1]);
    tasks[0].slot = b[0]; /* Duplicate a number already held by a pending state. */
    CHECK(pump_run(tasks, 2, 0) == PUMP_INVALID);
    CHECK(tasks[0].slot == b[0]);
    pending(&tasks[1]);
    /* The copied active state has a different address. A preceding fresh
     * task must not transfer its descriptor on this invalid batch. */
    struct pump_task mixed[2], original[2];
    init(&mixed[0], a[0]);
    memcpy(&mixed[1], &tasks[1], sizeof(mixed[1]));
    memcpy(original, mixed, sizeof(mixed));
    CHECK(pump_run(mixed, 2, 0) == PUMP_INVALID);
    CHECK(memcmp(mixed, original, sizeof(mixed)) == 0);
    CHECK(fcntl(a[0], F_GETFD) >= 0 && fcntl(b[0], F_GETFD) >= 0);
    tasks[1].status = pump(&tasks[1].state, PUMP_CANCEL, NULL, &tasks[1].result);
    CHECK(tasks[1].status == PUMP_CANCELLED && tasks[1].result == 0 && closed(b[0]));
    CHECK(pump_run(&tasks[1], 1, 0) == PUMP_DONE);
    CHECK(tasks[1].status == PUMP_CANCELLED && tasks[1].result == 0);
    CHECK(close(a[0]) == 0 && close(a[1]) == 0 && close(b[1]) == 0);
}

/* Flag validation also applies to the manual pump. A batch must refuse a
 * non-pollable fresh descriptor before taking any of the other slots. */
static void descriptor_admission(void)
{
    int p[2];
    struct pump_task tasks[2], saved[2];
    make_pipe(p);
    int writer = open("/dev/null", O_WRONLY | O_NONBLOCK);
    int event = open("/dev/null", O_EVTONLY | O_NONBLOCK);
    int executable = open("/usr/bin/true", O_EXEC | O_NONBLOCK);
    int search = open("/", O_SEARCH | O_NONBLOCK);
    int null = open("/dev/null", O_RDONLY | O_NONBLOCK);
    CHECK(writer >= 0 && event >= 0 && executable >= 0 && search >= 0 && null >= 0);
    const int unreadable[] = {writer, event, executable, search};
    for (size_t i = 0; i < sizeof(unreadable) / sizeof(*unreadable); ++i) {
        struct pump_state state = {{0}};
        int32_t slot = unreadable[i], result = SENTINEL;
        CHECK(pump(&state, PUMP_START, &slot, &result) == PUMP_NOT_NONBLOCKING);
        CHECK(slot == unreadable[i] && result == SENTINEL && fcntl(slot, F_GETFD) >= 0);
        init(&tasks[0], p[0]);
        init(&tasks[1], unreadable[i]);
        memcpy(saved, tasks, sizeof(tasks));
        CHECK(pump_run(tasks, 2, 0) == PUMP_NOT_NONBLOCKING);
        CHECK(memcmp(tasks, saved, sizeof(tasks)) == 0 && fcntl(p[0], F_GETFD) >= 0);
    }
    /* On Darwin /dev/null is readable by read(2), but poll(2) reports
     * POLLNVAL. The event loop cannot own it, while the manual API can. */
    struct pollfd watch = {null, POLLIN, 0};
    CHECK(poll(&watch, 1, 0) == 1 && (watch.revents & POLLNVAL));
    init(&tasks[0], p[0]);
    init(&tasks[1], null);
    memcpy(saved, tasks, sizeof(tasks));
    CHECK(pump_run(tasks, 2, 0) == PUMP_POLL_FAILED && errno == EBADF);
    CHECK(memcmp(tasks, saved, sizeof(tasks)) == 0);
    CHECK(fcntl(p[0], F_GETFD) >= 0 && fcntl(null, F_GETFD) >= 0);
    struct pump_state manual = {{0}};
    int32_t slot = null, result = SENTINEL;
    CHECK(pump(&manual, PUMP_START, &slot, &result) == PUMP_DONE);
    CHECK(slot == -1 && result == 0 && closed(null));
    CHECK(close(writer) == 0 && close(event) == 0 && close(executable) == 0 && close(search) == 0);
    CHECK(close(p[0]) == 0 && close(p[1]) == 0);
}

static void maximum_batch(void)
{
    struct pump_task tasks[PUMP_MAX_TASKS];
    for (int i = 0; i < PUMP_MAX_TASKS; ++i) init(&tasks[i], -1 - i);
    CHECK(pump_run(tasks, PUMP_MAX_TASKS, 0) == PUMP_DONE);
    CHECK(pump_run(tasks, PUMP_MAX_TASKS, -1) == PUMP_DONE);
    for (int i = 0; i < PUMP_MAX_TASKS; ++i) done(&tasks[i], -1 - i, -101);

    /* The first pipe owns descriptor zero. Zero is a real watch, including
     * for duplicate detection, and all 64 watches must fit in one round. */
    (void)close(STDIN_FILENO);
    for (int i = 0; i < PUMP_MAX_TASKS; ++i) {
        int p[2];
        unsigned char word[] = {0x80, (unsigned char)i};
        make_pipe(p);
        init(&tasks[i], p[0]);
        send_bytes(p[1], word, sizeof(word));
        CHECK(close(p[1]) == 0);
    }
    CHECK(tasks[0].slot == 0);
    int32_t second = tasks[1].slot;
    tasks[1].slot = 0;
    CHECK(pump_run(tasks, PUMP_MAX_TASKS, 0) == PUMP_INVALID);
    CHECK(tasks[0].slot == 0 && tasks[1].slot == 0);
    tasks[1].slot = second;
    CHECK(pump_run(tasks, PUMP_MAX_TASKS, 0) == PUMP_PENDING);
    for (int i = 0; i < PUMP_MAX_TASKS; ++i) pending(&tasks[i]);
    CHECK(pump_run(tasks, PUMP_MAX_TASKS, 0) == PUMP_DONE);
    for (int i = 0; i < PUMP_MAX_TASKS; ++i) done(&tasks[i], -1, 0x8000 + i);
    CHECK(closed(0));
}

/* A hot stream, a truncated stream and a blocked stream must all receive
 * service. The hot pipe has two words ready, so one round cannot reach EOF. */
static void interleaved(void)
{
    int blocked[2], hot[2], short_pipe[2];
    struct pump_task tasks[4];
    const unsigned char words[] = {0x12, 0x34, 0xab, 0xcd};
    const unsigned char byte[] = {0x80};
    make_pipe(blocked);
    make_pipe(hot);
    make_pipe(short_pipe);
    send_bytes(hot[1], words, sizeof(words));
    CHECK(close(hot[1]) == 0);
    send_bytes(short_pipe[1], byte, sizeof(byte));
    CHECK(close(short_pipe[1]) == 0);
    init(&tasks[0], blocked[0]);
    init(&tasks[1], hot[0]);
    init(&tasks[2], short_pipe[0]);
    init(&tasks[3], INT32_MIN);

    CHECK(pump_run(tasks, 4, 0) == PUMP_PENDING);
    pending(&tasks[0]);
    pending(&tasks[1]);
    pending(&tasks[2]);
    done(&tasks[3], INT32_MIN, -101);
    CHECK(pump_run(tasks, 4, 0) == PUMP_PENDING);
    pending(&tasks[0]);
    pending(&tasks[1]);
    done(&tasks[2], -1, -201);
    CHECK(closed(short_pipe[0]));

    /* A finite deadline must leave the unfinished task resumable. */
    int64_t start = millis();
    CHECK(pump_run(tasks, 4, 30) == PUMP_PENDING);
    CHECK(millis() - start >= 15);
    pending(&tasks[0]);
    done(&tasks[1], -1, 0x1234 + 0xabcd);
    done(&tasks[2], -1, -201);
    done(&tasks[3], INT32_MIN, -101);
    CHECK(closed(hot[0]));

    /* Split one word across calls to exercise the saved buffer offset. */
    send_bytes(blocked[1], (const unsigned char *)"\x7f", 1);
    CHECK(pump_run(tasks, 4, 0) == PUMP_PENDING);
    pending(&tasks[0]);
    send_bytes(blocked[1], (const unsigned char *)"\x42", 1);
    CHECK(close(blocked[1]) == 0);
    CHECK(pump_run(tasks, 4, -1) == PUMP_DONE);
    done(&tasks[0], -1, 0x7f42);
    CHECK(closed(blocked[0]));

    /* Reuse the descriptor number. A terminal batch must never close it. */
    int spare = open("/dev/null", O_RDONLY);
    CHECK(spare >= 0);
    if (spare != blocked[0]) {
        CHECK(dup2(spare, blocked[0]) == blocked[0]);
        CHECK(close(spare) == 0);
    }
    CHECK(pump_run(tasks, 4, 0) == PUMP_DONE);
    CHECK(pump_run(tasks, 4, -1) == PUMP_DONE);
    done(&tasks[0], -1, 0x7f42);
    done(&tasks[1], -1, 0x1234 + 0xabcd);
    done(&tasks[2], -1, -201);
    done(&tasks[3], INT32_MIN, -101);
    CHECK(fcntl(blocked[0], F_GETFD) >= 0 && close(blocked[0]) == 0);
}

/* The producer waits until the first byte is drained before sending the
 * remainder. The host makes one blocking pump_run call throughout. */
static void producer_wait(void)
{
    int p[2];
    struct pump_task task;
    make_pipe(p);
    send_bytes(p[1], (const unsigned char *)"\x81", 1);
    pid_t child = fork();
    CHECK(child >= 0);
    if (child == 0) {
        struct timespec pause = {0, 1000000};
        for (;;) {
            int queued = -1;
            if (ioctl(p[0], FIONREAD, &queued) != 0 || queued < 0) _exit(2);
            if (queued == 0) break;
            (void)nanosleep(&pause, NULL);
        }
        send_bytes(p[1], (const unsigned char *)"\x02\x03\xf4", 3);
        (void)close(p[0]);
        (void)close(p[1]);
        _exit(0);
    }
    producer = (sig_atomic_t)child;
    CHECK(close(p[1]) == 0);
    init(&task, p[0]);
    CHECK(pump_run(&task, 1, -1) == PUMP_DONE);
    done(&task, -1, 0x8102 + 0x03f4);
    CHECK(closed(p[0]));
    int status;
    pid_t reaped;
    do {
        reaped = waitpid(child, &status, 0);
    } while (reaped < 0 && errno == EINTR);
    producer = 0;
    CHECK(reaped == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

int main(void)
{
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = timeout_handler;
    CHECK(sigemptyset(&action.sa_mask) == 0 && sigaction(SIGALRM, &action, NULL) == 0);
    alarm(20);
    preflight();
    descriptor_admission();
    maximum_batch();
    interleaved();
    producer_wait();
    alarm(0);
    return 0;
}
