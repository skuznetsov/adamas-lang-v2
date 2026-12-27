#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "first_pipe:%d: %s\n", __LINE__, #e); return 1; } } while (0)

struct late_byte {
    int monitor;
    int writer;
    int status;
};

static void *send_late_byte(void *arg)
{
    struct late_byte *late = arg;
    int available;
    /* The process alarm bounds a stalled reader without a timing guess. */
    while (ioctl(late->monitor, FIONREAD, &available) == 0) {
        if (!available) {
            const unsigned char tail = 0x34;
            late->status = write(late->writer, &tail, 1) != 1;
            return NULL;
        }
        (void)sched_yield();
    }
    late->status = 1;
    return NULL;
}

static int make_pipe(int p[2])
{
    int flags;
    if (pipe(p) != 0)
        return 0;
    flags = fcntl(p[0], F_GETFL);
    if (flags < 0 || fcntl(p[0], F_SETFL, flags | O_NONBLOCK) < 0)
        return 0;
    return 1;
}

static int closed_fd(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

static int invoke(int left_fd, int right_fd, int left_width, int right_width,
                  int left_turns, int right_turns, int expected)
{
    int32_t left = left_fd;
    int32_t right = right_fd;
    struct first_pipe_result out = {0};
    int status = first_pipe(&left, &right, left_width, right_width,
                            left_turns, right_turns, &out);
    if (status != FIRST_PIPE_OK || out.value != expected || out.detail != 0 ||
        out.cleanup != 0 || left != -1 || right != -1 ||
        !closed_fd(left_fd) || !closed_fd(right_fd)) {
        fprintf(stderr,
                "first_pipe: status %d value %d detail %d cleanup %d slots %d,%d\n",
                status, out.value, out.detail, out.cleanup, left, right);
        return 0;
    }
    return 1;
}

int main(void)
{
    alarm(10);

    /* Left wins with a zero byte while the right reader stays open and empty. */
    int left_pipe[2], right_pipe[2];
    CHECK(make_pipe(left_pipe) && make_pipe(right_pipe));
    const unsigned char zero = 0;
    CHECK(write(left_pipe[1], &zero, 1) == 1);
    CHECK(invoke(left_pipe[0], right_pipe[0], 1, 1, 0, 0, 0));
    CHECK(close(left_pipe[1]) == 0 && close(right_pipe[1]) == 0);

    /* Right wins with the left reader permanently parked on an open pipe. */
    CHECK(make_pipe(left_pipe) && make_pipe(right_pipe));
    const unsigned char right_value = 0x2a;
    CHECK(write(right_pipe[1], &right_value, 1) == 1);
    CHECK(invoke(left_pipe[0], right_pipe[0], 1, 1, 0, 0, 0x2a));
    CHECK(close(left_pipe[1]) == 0 && close(right_pipe[1]) == 0);

    /* Left EOF is available first; right supplies its second byte only after
     * the first byte has actually been consumed by the suspended reader. */
    CHECK(make_pipe(left_pipe) && make_pipe(right_pipe));
    CHECK(close(left_pipe[1]) == 0);
    const unsigned char prefix = 0x12;
    CHECK(write(right_pipe[1], &prefix, 1) == 1);
    int monitor = dup(right_pipe[0]);
    CHECK(monitor >= 0);
    struct late_byte late = {monitor, right_pipe[1], 0};
    pthread_t sender;
    CHECK(pthread_create(&sender, NULL, send_late_byte, &late) == 0);
    CHECK(invoke(left_pipe[0], right_pipe[0], 1, 2, 0, 8, 0x1234));
    CHECK(pthread_join(sender, NULL) == 0 && late.status == 0);
    CHECK(close(monitor) == 0 && close(right_pipe[1]) == 0);

    /* The right EOF completes first, but all-fail returns the first task's
     * original typed error after the left reader's scheduler-turn delay. */
    CHECK(make_pipe(left_pipe) && make_pipe(right_pipe));
    CHECK(close(left_pipe[1]) == 0 && close(right_pipe[1]) == 0);
    CHECK(invoke(left_pipe[0], right_pipe[0], 1, 1, 8, 0, -101));

    /* The losing left reader consumes a prefix and parks for byte two. Its
     * cancellation cannot put that already-read prefix back into the pipe. */
    CHECK(make_pipe(left_pipe) && make_pipe(right_pipe));
    const unsigned char consumed = 0x5a;
    CHECK(write(left_pipe[1], &consumed, 1) == 1);
    CHECK(write(right_pipe[1], &zero, 1) == 1);
    monitor = dup(left_pipe[0]);
    CHECK(monitor >= 0);
    int queued = -1;
    CHECK(ioctl(monitor, FIONREAD, &queued) == 0 && queued == 1);
    CHECK(invoke(left_pipe[0], right_pipe[0], 2, 1, 0, 0, 0));
    CHECK(ioctl(monitor, FIONREAD, &queued) == 0 && queued == 0);
    CHECK(close(monitor) == 0);
    CHECK(close(left_pipe[1]) == 0 && close(right_pipe[1]) == 0);

    return 0;
}
