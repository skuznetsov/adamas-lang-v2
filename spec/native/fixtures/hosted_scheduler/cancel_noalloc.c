#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "cancel_noalloc:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
int main(void)
{
    alarm(10);
    for (int i = 0; i < 2; ++i) {
        int p[2];
        CHECK(pipe(p) == 0 && fcntl(p[0], F_SETFL, O_NONBLOCK) == 0);
        CHECK(write(p[1], "x", 1) == 1);
        int32_t slot = p[0];
        struct flow_result out = {0};
        int status = flow(&slot, i ? -1 : 42, &out);
        CHECK(slot == -1 && out.cleanup == 0 && fcntl(p[0], F_GETFD) == -1 && errno == EBADF);
        if (i) CHECK(status == FLOW_CANCELLED && out.value == 0);
        else CHECK(status == FLOW_OK && out.value == 42 && out.detail == 0);
        CHECK(close(p[1]) == 0);
    }
    return 0;
}
