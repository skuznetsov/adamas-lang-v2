/* A Linux O_PATH descriptor is not a usable nonblocking read descriptor.
 * Reject the whole batch before taking either slot.
 */
#define _GNU_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "linux admission:%d: %s\n", __LINE__, #e); return 1; } } while (0)

int main(void)
{
    alarm(10);
    int a[2], b[2];
    CHECK(pipe(a) == 0 && pipe(b) == 0);
    CHECK(fcntl(a[0], F_SETFL, O_NONBLOCK) == 0);
    int path = open("/dev/null", O_PATH | O_NONBLOCK);
    CHECK(path >= 0);
    int flags = fcntl(path, F_GETFL);
    CHECK(flags >= 0 && (flags & O_PATH));
    int32_t first = a[0], second = path;
    struct admission_result out = {0};
    second = INT32_MAX;
    errno = EDOM;
    CHECK(admission(&first, &second, &out) == ADMISSION_INVALID);
    CHECK(errno == EDOM && out.detail == EBADF && !out.cleanup);
    CHECK(first == a[0] && second == INT32_MAX);
    second = path;
    CHECK(admission(&first, &second, &out) == ADMISSION_INVALID);
    CHECK(first == a[0] && second == path && !out.value && !out.cleanup);
    CHECK(fcntl(first, F_GETFD) >= 0 && fcntl(second, F_GETFD) >= 0);
    second = b[0];
    CHECK(write(a[1], "\x07", 1) == 1 && write(b[1], "\x03", 1) == 1);
    CHECK(admission(&first, &second, &out) == ADMISSION_INVALID);
    CHECK(first == a[0] && second == b[0]);
    CHECK(admission(&first, &first, &out) == ADMISSION_INVALID);
    CHECK(fcntl(b[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(admission(&first, &second, &out) == ADMISSION_OK);
    CHECK(first == -1 && second == -1 && out.value == 10 && !out.detail && !out.cleanup);
    CHECK(fcntl(a[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(fcntl(b[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(close(path) == 0 && close(a[1]) == 0 && close(b[1]) == 0);
    return 0;
}
