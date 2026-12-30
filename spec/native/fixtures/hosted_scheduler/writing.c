/* The host owns SIGPIPE policy. Interpose only writes to the transferred
 * output descriptor to exercise interruption, backpressure and short writes.
 */
#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "writing:%d: %s\n", __LINE__, #e); return 1; } } while (0)

#if !AD_TEST_NO_ALLOC
static int target = -1, inject, calls;

ssize_t write(int fd, const void *buf, size_t count)
{
    ssize_t (*real_write)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
    if (!real_write) _exit(90);
    if (fd == target && inject) {
        ++calls;
        if (calls == 1) { errno = EINTR; return -1; }
        if (calls == 2) { errno = EAGAIN; return -1; }
        if (count > 1) count = 1;
    }
    return real_write(fd, buf, count);
}

#endif

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL, 0);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static int closed(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD, 0) == -1 && errno == EBADF;
}

/* Access rejection must leave the entire batch with the caller. */
static int rejected(int first, int second)
{
    int32_t a = first, b = second;
    struct writing_result out = {0};
    CHECK(writing(&a, &b, 1, 1, &out) == WRITING_INVALID);
    CHECK(a == first && b == second && out.value == 0 && out.cleanup == 0);
    CHECK(fcntl(first, F_GETFD) >= 0 && fcntl(second, F_GETFD) >= 0);
    return 0;
}

static int successful(int32_t value, int width, int scripted)
{
    int p[2], s[2];
    unsigned char expected[3], got[3] = {0};
    CHECK(pipe(p) == 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    CHECK(nonblock(p[1]) && nonblock(s[0]));
    CHECK(write(s[1], "\x12\x34", 2) == 2);
    for (int i = 0; i < width; ++i)
        expected[i] = (unsigned char)((uint32_t)value >> (8 * (width - i - 1)));
#if !AD_TEST_NO_ALLOC
    target = p[1]; inject = scripted; calls = 0;
#else
    (void)scripted;
#endif
    int32_t output = p[1], duplex = s[0];
    struct writing_result out = {0};
    CHECK(writing(&output, &duplex, value, width, &out) == WRITING_OK);
#if !AD_TEST_NO_ALLOC
    inject = 0; target = -1;
#endif
    CHECK(output == -1 && duplex == -1 && out.value == 2 * width + 0x1234);
    CHECK(out.detail == 0 && out.cleanup == 0);
    CHECK(closed(p[1]) && closed(s[0]));
#if !AD_TEST_NO_ALLOC
    CHECK(!scripted || calls >= width + 2);
#endif
    CHECK(read(p[0], got, (size_t)width) == width);
    for (int i = 0; i < width; ++i) CHECK(got[i] == expected[i]);
    CHECK(read(s[1], got, (size_t)width) == width);
    for (int i = 0; i < width; ++i) CHECK(got[i] == expected[i]);
    CHECK(close(p[0]) == 0 && close(s[1]) == 0);
    return 0;
}

static int invalid_value(int32_t value, int width)
{
    int p[2], s[2];
    CHECK(pipe(p) == 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    CHECK(nonblock(p[1]) && nonblock(s[0]));
    int32_t output = p[1], duplex = s[0];
    struct writing_result out = {0};
    CHECK(writing(&output, &duplex, value, width, &out) == WRITING_INVALID);
    CHECK(output == -1 && duplex == -1 && out.value == 0 && out.cleanup == 0);
    CHECK(closed(p[1]) && closed(s[0]));
    unsigned char byte;
    CHECK(read(p[0], &byte, 1) == 0 && read(s[1], &byte, 1) == 0);
    CHECK(close(p[0]) == 0 && close(s[1]) == 0);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(signal(SIGPIPE, SIG_IGN) != SIG_ERR);
    int p[2], s[2];
    CHECK(pipe(p) == 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    CHECK(nonblock(p[0]) && nonblock(s[0]));
    CHECK(rejected(p[0], s[0]) == 0); /* Read-only output. */
    CHECK(close(p[0]) == 0 && close(p[1]) == 0);
    CHECK(pipe(p) == 0 && nonblock(p[0]) && nonblock(p[1]));
    CHECK(rejected(p[1], p[0]) == 0); /* Write-only duplex. */
    CHECK(close(p[0]) == 0 && close(p[1]) == 0);
    CHECK(close(s[0]) == 0 && close(s[1]) == 0);

    CHECK(successful(0x7f, 1, 0) == 0);
    CHECK(successful(0x1234, 2, 0) == 0);
    CHECK(successful(0x123456, 3, 1) == 0);
    CHECK(invalid_value(-1, 1) == 0 && invalid_value(256, 1) == 0);
    CHECK(invalid_value(0, 0) == 0 && invalid_value(0, 4) == 0);

    /* A closed reader produces EPIPE under the host's SIGPIPE policy. */
    CHECK(pipe(p) == 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    CHECK(nonblock(p[1]) && nonblock(s[0]) && close(p[0]) == 0);
    CHECK(write(s[1], "\x00\x01", 2) == 2);
    int32_t output = p[1], duplex = s[0];
    struct writing_result out = {0};
    CHECK(writing(&output, &duplex, 1, 1, &out) == WRITING_IO);
    CHECK(output == -1 && duplex == -1 && out.detail == EPIPE && out.cleanup == 0);
    CHECK(closed(p[1]) && closed(s[0]) && close(s[1]) == 0);
    return 0;
}
