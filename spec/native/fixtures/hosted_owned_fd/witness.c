#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifdef __cplusplus
#include <type_traits>
static_assert(std::is_same_v<decltype(&consume_stream), int32_t (*)(int32_t *, int32_t)>);
#else
_Static_assert(_Generic(&consume_stream, int32_t (*)(int32_t *, int32_t): 1, default: 0),
               "expected an Int32 descriptor slot, mode and Int32 result");
#endif

/* A watchdog also reaps the split producer if a faulty consumer never returns. */
static volatile sig_atomic_t producer_pid;

static void timed_out(int signal_number)
{
    (void)signal_number;
    if (producer_pid > 0) {
        const pid_t child = (pid_t)producer_pid;
        int status;
        (void)kill(child, SIGKILL);
        while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    }
    {
        static const char message[] = "consume_stream timed out\n";
        (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    }
    _exit(124);
}

static int write_all(int fd, const unsigned char *bytes, size_t length)
{
    while (length != 0) {
        const ssize_t n = write(fd, bytes, length);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {
            return 1;
        }
        bytes += (size_t)n;
        length -= (size_t)n;
    }
    return 0;
}

static int is_closed(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

/* The caller retains the numeric descriptor to check ownership after the call. */
static int call(int fd, int32_t mode, int32_t expected, const char *label)
{
    struct { int32_t before, slot, after; } state = {111, (int32_t)fd, 222};
    alarm(10);
    const int32_t result = consume_stream(&state.slot, mode);
    alarm(0);
    const int closed = fd < 0 || is_closed(fd);
    if (result == expected && state.slot == (fd < 0 ? fd : -1) &&
        state.before == 111 && state.after == 222 && closed) {
        return 0;
    }
    fprintf(stderr, "%s mode %d fd %d: result %d (expected %d), slot %d, guards %d/%d, closed %d\n",
            label, (int)mode, fd, (int)result, (int)expected, (int)state.slot,
            (int)state.before, (int)state.after, closed);
    return 1;
}

/* A duplicate shares the stream offset; check that early exit consumed no extra bytes. */
static int check_tail(int fd, const unsigned char *expected, size_t length)
{
    unsigned char actual[16];
    size_t used = 0;
    if (length >= sizeof(actual)) {
        (void)close(fd);
        return 1;
    }
    while (used <= length) {
        const ssize_t n = read(fd, actual + used, length + 1 - used);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n < 0) {
            break;
        }
        if (n == 0) {
            const int valid = used == length && memcmp(actual, expected, length) == 0;
            (void)close(fd);
            return !valid;
        }
        used += (size_t)n;
    }
    (void)close(fd);
    fprintf(stderr, "unexpected data or error on retained duplicate\n");
    return 1;
}

static int finite_pipe(int32_t mode, const unsigned char *bytes, size_t size,
                       int32_t expected, size_t consumed, const char *label)
{
    int ends[2];
    if (pipe(ends) != 0) {
        perror("pipe");
        return 1;
    }
    const int retained = dup(ends[0]);
    if (retained < 0 || write_all(ends[1], bytes, size) != 0) {
        perror("prepare pipe");
        if (retained >= 0) {
            (void)close(retained);
        }
        (void)close(ends[0]);
        (void)close(ends[1]);
        return 1;
    }
    (void)close(ends[1]);
    int failed = call(ends[0], mode, expected, label);
    failed |= check_tail(retained, bytes + consumed, size - consumed);
    return failed;
}

/* The child sends the rest only after FIONREAD observes the first byte drained.
 * Thus the first word spans two reads even if the processes run in any order. */
static int split_stream(int socket_stream, int32_t mode, unsigned char high, unsigned char low)
{
    int ends[2];
    const int opened = socket_stream ? socketpair(AF_UNIX, SOCK_STREAM, 0, ends) : pipe(ends);
    if (opened != 0) {
        perror("split stream");
        return 1;
    }
    const unsigned char tail[] = {low, 0x00, 0xff, 0x01, 0x02};
    if (write_all(ends[1], &high, 1) != 0) {
        perror("split prefix");
        (void)close(ends[0]);
        (void)close(ends[1]);
        return 1;
    }
    const pid_t child = fork();
    if (child < 0) {
        perror("fork");
        (void)close(ends[0]);
        (void)close(ends[1]);
        return 1;
    }
    if (child == 0) {
        struct timespec start, now;
        const struct timespec pause = {0, 1000000};
        if (clock_gettime(CLOCK_MONOTONIC, &start) != 0) {
            _exit(10);
        }
        for (;;) {
            int queued = -1;
            if (ioctl(ends[0], FIONREAD, &queued) != 0 || queued < 0) {
                _exit(11);
            }
            if (queued == 0) {
                break;
            }
            if (clock_gettime(CLOCK_MONOTONIC, &now) != 0 || now.tv_sec - start.tv_sec >= 5) {
                _exit(12);
            }
            (void)nanosleep(&pause, NULL);
        }
        const int failed = write_all(ends[1], tail, sizeof(tail));
        (void)close(ends[1]);
        (void)close(ends[0]);
        _exit(failed ? 13 : 0);
    }
    producer_pid = (sig_atomic_t)child;
    (void)close(ends[1]);
    const int32_t expected = (int32_t)high * 256 + (int32_t)low + 255 + 258;
    int failed = call(ends[0], mode, expected, "split stream");
    int status = 0;
    pid_t reaped;
    do {
        reaped = waitpid(child, &status, 0);
    } while (reaped < 0 && errno == EINTR);
    producer_pid = 0;
    if (reaped != child || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        fprintf(stderr, "split producer failed: wait status %d\n", status);
        failed = 1;
    }
    return failed;
}

static int read_error_cases(void)
{
    int ends[2];
    if (pipe(ends) != 0) {
        return 1;
    }
    (void)close(ends[0]);
    /* Reading a write-only pipe end fails; closing it still succeeds. */
    int failed = call(ends[1], 0, -1000 - EBADF * 10, "write-only descriptor");

    if (pipe(ends) != 0) {
        return 1;
    }
    const int stale = ends[0];
    (void)close(ends[0]);
    (void)close(ends[1]);
    if (!is_closed(stale)) {
        return 1;
    }
    /* Explicit close fails alone; a pull on the same stale fd also fails. */
    failed |= call(stale, 2, -2000 - EBADF, "close failure");
    failed |= call(stale, 0, -3000 - EBADF * 100 - EBADF, "read and close failure");

    if (pipe(ends) != 0) {
        return 1;
    }
    const int flags = fcntl(ends[0], F_GETFL);
    const unsigned char partial[] = {0x12, 0x34, 0xab};
    if (flags < 0 || fcntl(ends[0], F_SETFL, flags | O_NONBLOCK) < 0 ||
        write_all(ends[1], partial, sizeof(partial)) != 0) {
        (void)close(ends[0]);
        (void)close(ends[1]);
        return 1;
    }
    /* A complete word precedes a partial word, then the open pipe would block. */
    failed |= call(ends[0], 0, -1000 - EAGAIN * 10 - 1, "partial nonblocking read");
    (void)close(ends[1]);

    if (pipe(ends) != 0) {
        return 1;
    }
    const int empty_flags = fcntl(ends[0], F_GETFL);
    if (empty_flags < 0 || fcntl(ends[0], F_SETFL, empty_flags | O_NONBLOCK) < 0) {
        (void)close(ends[0]);
        (void)close(ends[1]);
        return 1;
    }
    failed |= call(ends[0], 2, 42, "close before any pull");
    (void)close(ends[1]);
    return failed;
}

/* Descriptor zero is a valid owned descriptor. Keep an independent open file
 * alive as well, so closing unrelated descriptors cannot pass this check. */
static int descriptor_zero(void)
{
    const pid_t child = fork();
    if (child < 0) {
        perror("fork descriptor zero");
        return 1;
    }
    if (child == 0) {
        int ends[2];
        const unsigned char word[] = {0x81, 0x02};
        if (pipe(ends) != 0) {
            _exit(2);
        }
        const int unrelated = open("/dev/null", O_RDONLY);
        if (unrelated < 0 || write_all(ends[1], word, sizeof(word)) != 0) {
            _exit(2);
        }
        (void)close(ends[1]);
        if (ends[0] != STDIN_FILENO) {
            if (dup2(ends[0], STDIN_FILENO) != STDIN_FILENO) {
                _exit(2);
            }
            (void)close(ends[0]);
        }
        int failed = call(STDIN_FILENO, 0, 33026, "descriptor zero");
        unsigned char byte;
        if (fcntl(unrelated, F_GETFD) < 0 || read(unrelated, &byte, 1) != 0 ||
            close(unrelated) != 0) {
            failed = 1;
        }
        _exit(failed ? 1 : 0);
    }
    producer_pid = (sig_atomic_t)child;
    alarm(15);
    int status = 0;
    pid_t reaped;
    do {
        reaped = waitpid(child, &status, 0);
    } while (reaped < 0 && errno == EINTR);
    alarm(0);
    producer_pid = 0;
    if (reaped != child || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        fprintf(stderr, "descriptor zero child failed: wait status %d\n", status);
        return 1;
    }
    return 0;
}

int main(void)
{
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = timed_out;
    if (sigemptyset(&action.sa_mask) != 0 || sigaction(SIGALRM, &action, NULL) != 0) {
        return 2;
    }

    const unsigned char words[] = {0xff, 0x02, 0x00, 0xff, 0x01, 0x02};
    const unsigned char truncated[] = {0x12, 0x34, 0xab};
    const unsigned char one[] = {0xff};
    int failed = 0;
    failed |= call(-1, 0, -101, "negative slot");
    failed |= call(-2, 2, -101, "negative slot");
    failed |= call(INT32_MIN, 3, -101, "negative slot");

    /* Empty input is EOF, except that mode 2 explicitly closes first. */
    for (int32_t mode = 0; mode <= 5; ++mode) {
        failed |= finite_pipe(mode, words, 0, mode == 2 ? 42 : 0, 0, "empty stream");
        failed |= finite_pipe(mode, one, sizeof(one), mode == 2 ? 42 : -201,
                              mode == 2 ? 0 : 1, "one byte EOF");
    }
    failed |= finite_pipe(0, words, sizeof(words), 65795, sizeof(words), "sum");
    failed |= finite_pipe(1, words, sizeof(words), 65282, 2, "early return");
    failed |= finite_pipe(2, words, sizeof(words), 42, 0, "explicit close");
    failed |= finite_pipe(3, words, sizeof(words), -404, 2, "processing failure");
    failed |= finite_pipe(4, words, sizeof(words), 65282, 2, "break");
    failed |= finite_pipe(5, words, sizeof(words), 65795, sizeof(words), "terminal replay");
    failed |= finite_pipe(0, truncated, sizeof(truncated), -201, sizeof(truncated), "truncated after item");
    failed |= finite_pipe(5, truncated, sizeof(truncated), -201, sizeof(truncated), "truncated replay");
    failed |= read_error_cases();
    failed |= split_stream(0, 0, 0xff, 0x00);
    failed |= split_stream(1, 5, 0x00, 0xff);
    failed |= descriptor_zero();
    return failed ? 1 : 0;
}
