/* Real nonblocking writes and the host's SIGPIPE policy. */
#define _GNU_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "linux writing:%d: %s\n", __LINE__, #e); return 1; } } while (0)

static int nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static int closed(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

static int successful(int32_t value, int width)
{
    int p[2], s[2];
    unsigned char expected[3], got[3] = {0};
    CHECK(pipe(p) == 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    CHECK(nonblock(p[1]) && nonblock(s[0]));
    CHECK(write(s[1], "\x12\x34", 2) == 2);
    for (int i = 0; i < width; ++i)
        expected[i] = (unsigned char)((uint32_t)value >> (8 * (width - i - 1)));
    int32_t output = p[1], duplex = s[0];
    struct writing_result out = {0};
    CHECK(writing(&output, &duplex, value, width, &out) == WRITING_OK);
    CHECK(output == -1 && duplex == -1 && out.value == 2 * width + 0x1234);
    CHECK(!out.detail && !out.cleanup && closed(p[1]) && closed(s[0]));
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
    CHECK(output == -1 && duplex == -1 && !out.value && !out.cleanup);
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
    int32_t output = p[0], duplex = s[0];
    struct writing_result out = {0};
    CHECK(writing(&output, &duplex, 1, 1, &out) == WRITING_INVALID);
    CHECK(output == p[0] && duplex == s[0]);
    CHECK(close(p[0]) == 0 && close(p[1]) == 0 && close(s[0]) == 0 && close(s[1]) == 0);
    CHECK(successful(0x7f, 1) == 0 && successful(0x1234, 2) == 0 && successful(0x123456, 3) == 0);
    CHECK(invalid_value(-1, 1) == 0 && invalid_value(256, 1) == 0);
    CHECK(invalid_value(0, 0) == 0 && invalid_value(0, 4) == 0);
    CHECK(pipe(p) == 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    CHECK(nonblock(p[1]) && nonblock(s[0]) && close(p[0]) == 0);
    CHECK(write(s[1], "\x00\x01", 2) == 2);
    output = p[1]; duplex = s[0];
    errno = EDOM;
    CHECK(writing(&output, &duplex, 1, 1, &out) == WRITING_IO);
    CHECK(errno == EDOM);
    CHECK(output == -1 && duplex == -1 && out.detail == EPIPE && !out.cleanup);
    CHECK(closed(p[1]) && closed(s[0]) && close(s[1]) == 0);
    return 0;
}
