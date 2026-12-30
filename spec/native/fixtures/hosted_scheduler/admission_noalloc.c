#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "admission_noalloc:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
int main(void)
{
    alarm(10);
    int a[2], b[2];
    CHECK(pipe(a) == 0 && pipe(b) == 0);
    CHECK(fcntl(a[0], F_SETFL, O_NONBLOCK) == 0);
    int32_t first = a[0], second = b[0];
    struct admission_result out = {0};
    CHECK(write(a[1], "\x07", 1) == 1 && write(b[1], "\x03", 1) == 1);
    CHECK(admission(&first, &second, &out) == ADMISSION_INVALID);
    CHECK(first == a[0] && second == b[0] && out.value == 0 && out.cleanup == 0);
    CHECK(admission(&first, &first, &out) == ADMISSION_INVALID);
    CHECK(first == a[0] && fcntl(first, F_GETFD) >= 0);
    CHECK(fcntl(b[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(admission(&first, &second, &out) == ADMISSION_OK);
    CHECK(first == -1 && second == -1 && out.value == 10 && !out.detail && !out.cleanup);
    CHECK(fcntl(a[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(fcntl(b[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(close(a[1]) == 0 && close(b[1]) == 0);
    return 0;
}
