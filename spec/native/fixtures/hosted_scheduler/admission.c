#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "admission:%d: %s\n", __LINE__, #e); return 1; } } while (0)

/* Inject poll outcomes for one descriptor while forwarding all other calls.
 * The descriptor remains open: rejection must leave the caller's batch intact.
 */
static int inject_fd = -1, inject_error, injected;
static int attempts, expected_count;
int poll(struct pollfd *fds, nfds_t n, int timeout)
{
    if (expected_count) {
        if (timeout || n != (nfds_t)expected_count) _exit(91);
        ++attempts;
        for (nfds_t i = 0; i < n; ++i)
            if (fds[i].events != POLLIN || fds[i].revents) _exit(92);
    }
    for (nfds_t i = 0; i < n; ++i) {
        if (fds[i].fd != inject_fd || !inject_error)
            continue;
        int e = inject_error;
        inject_error = 0;
        ++injected;
        if (e == -1) {
            fds[i].revents = POLLNVAL;
            return 1;
        }
        if (e == EINTR) fds[0].revents = POLLNVAL;
        errno = e;
        return -1;
    }
    int (*real_poll)(struct pollfd *, nfds_t, int) = dlsym(RTLD_NEXT, "poll");
    if (!real_poll) _exit(90);
    return real_poll(fds, n, timeout);
}

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

/* A rejected batch must leave both the first descriptor and its data intact. */
static int rejected(int second, int expected, int detail, int injected_error)
{
    int p[2];
    CHECK(pipe(p) == 0 && nonblock(p[0]));
    CHECK(write(p[1], "\x07", 1) == 1);
    int32_t a = p[0], b = second;
    struct admission_result out = {0, 0, 0};
    inject_fd = second;
    inject_error = injected_error;
    injected = 0;
    int status = admission(&a, &b, &out);
    if (status != expected || a != p[0] || b != second)
        fprintf(stderr, "status %d (expected %d), slots %d/%d (expected %d/%d), detail %d\n",
                status, expected, a, b, p[0], second, out.detail);
    CHECK(status == expected && a == p[0] && b == second);
    CHECK(out.value == 0 && out.cleanup == 0 && (detail < 0 || out.detail == detail));
    CHECK(injected == (injected_error != 0));
    CHECK(fcntl(p[0], F_GETFD) >= 0 && fcntl(second, F_GETFD) >= 0);
    unsigned char byte = 0;
    CHECK(read(p[0], &byte, 1) == 1 && byte == 7);
    CHECK(close(p[0]) == 0 && close(p[1]) == 0);
    return 0;
}

static int accepted(int second, int expected_value, int injected_error)
{
    int p[2];
    CHECK(pipe(p) == 0 && nonblock(p[0]));
    CHECK(write(p[1], "\x07", 1) == 1);
    int32_t a = p[0], b = second;
    struct admission_result out = {0, 0, 0};
    inject_fd = second;
    inject_error = injected_error;
    injected = 0;
    attempts = 0;
    expected_count = 2;
    int status = admission(&a, &b, &out);
    expected_count = 0;
    CHECK(attempts == 1 + (injected_error == EINTR));
    CHECK(status == ADMISSION_OK && a == -1 && b == -1);
    CHECK(out.value == expected_value && out.detail == 0 && out.cleanup == 0);
    CHECK(injected == (injected_error != 0));
    errno = 0;
    CHECK(fcntl(second, F_GETFD) == -1 && errno == EBADF);
    CHECK(close(p[1]) == 0);
    return 0;
}

/* An earlier watch failure wins even when a later slot fails validation. */
static int prefix_failure(int error, int expected, int detail)
{
    int p[2];
    CHECK(pipe(p) == 0 && nonblock(p[0]));
    int32_t a = p[0], b = p[1]; /* blocking and write-only */
    struct admission_result out = {0};
    inject_fd = a;
    inject_error = error;
    attempts = injected = 0;
    expected_count = 1;
    CHECK(admission(&a, &b, &out) == expected);
    expected_count = 0;
    CHECK(attempts == 1 && injected == (error != 0));
    CHECK(out.detail == detail && !out.cleanup && !out.value);
    CHECK(a == p[0] && b == p[1]);
    CHECK(close(a) == 0 && close(b) == 0);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!prefix_failure(-1, ADMISSION_INVALID, EBADF));
    CHECK(!prefix_failure(EIO, ADMISSION_IO, EIO));
    CHECK(!prefix_failure(0, ADMISSION_INVALID, 0));
    int p[2];
    CHECK(pipe(p) == 0 && nonblock(p[1]));
    CHECK(rejected(p[1], ADMISSION_INVALID, -1, 0) == 0);
    CHECK(close(p[0]) == 0 && close(p[1]) == 0);

    int event = open("/dev/null", O_EVTONLY | O_NONBLOCK);
    CHECK(event >= 0);
    CHECK(rejected(event, ADMISSION_INVALID, -1, 0) == 0);
    CHECK(close(event) == 0);

    int execfd = open("/bin/sh", O_EXEC | O_NONBLOCK);
    CHECK(execfd >= 0);
    CHECK(rejected(execfd, ADMISSION_INVALID, -1, 0) == 0);
    CHECK(close(execfd) == 0);

    CHECK(pipe(p) == 0 && nonblock(p[0]));
    CHECK(rejected(p[0], ADMISSION_INVALID, -1, -1) == 0);
    CHECK(rejected(p[0], ADMISSION_IO, EIO, EIO) == 0);
    CHECK(write(p[1], "\x03", 1) == 1);
    CHECK(accepted(p[0], 10, EINTR) == 0);
    CHECK(close(p[1]) == 0);

    CHECK(pipe(p) == 0 && nonblock(p[0]));
    CHECK(close(p[1]) == 0);
    CHECK(accepted(p[0], 6, 0) == 0); /* POLLHUP and EOF */

    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, p) == 0 && nonblock(p[0]));
    CHECK(write(p[1], "\x03", 1) == 1);
    CHECK(accepted(p[0], 10, 0) == 0); /* O_RDWR */
    CHECK(close(p[1]) == 0);

    /* Darwin poll may report POLLNVAL for /dev/null even though read returns
     * EOF. Match the platform's poll capability without losing ownership.
     */
    int nullfd = open("/dev/null", O_RDONLY | O_NONBLOCK);
    CHECK(nullfd >= 0);
    struct pollfd watch = {nullfd, POLLIN, 0};
    CHECK(poll(&watch, 1, 0) >= 0);
    if (watch.revents & POLLNVAL) {
        CHECK(rejected(nullfd, ADMISSION_INVALID, -1, 0) == 0);
        CHECK(close(nullfd) == 0);
    } else {
        CHECK(accepted(nullfd, 6, 0) == 0);
    }
    return 0;
}
