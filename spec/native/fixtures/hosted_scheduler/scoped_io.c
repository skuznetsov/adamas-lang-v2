#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "scoped_io:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

int main(void)
{
    alarm(10);
    int previous = -1;
    for (int i = 0; i < 2; ++i) {
        int p[2];
        CHECK(pipe(p) == 0);
        /* The next call must reuse the just-cleaned descriptor number. */
        if (previous >= 0 && p[0] != previous) {
            CHECK(dup2(p[0], previous) == previous);
            CHECK(close(p[0]) == 0);
            p[0] = previous;
        }
        if (previous >= 0) CHECK(p[0] == previous);
        CHECK(fcntl(p[0], F_SETFL, O_NONBLOCK) == 0);

        int32_t slot = p[0];
        struct scoped_io_result out = {0};
        int status = scoped_io(&slot, &out);
        CHECK(status == SCOPED_IO_OK && slot == -1 && out.value == 92 && out.cleanup == 0);
        errno = 0;
        CHECK(fcntl(p[0], F_GETFD) == -1 && errno == EBADF);
        CHECK(close(p[1]) == 0);
        previous = p[0];
    }
    return 0;
}
