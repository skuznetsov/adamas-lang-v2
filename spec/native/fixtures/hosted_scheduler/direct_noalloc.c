#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "direct_noalloc:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
int main(void)
{
    alarm(10);
    struct flow_result out = {0};
    int p[2];
    CHECK(pipe(p) == 0);
    int32_t slot = p[0];
    CHECK(flow(&slot, 0, &out) == FLOW_INVALID && slot == p[0]); /* blocking */
    CHECK(flow(NULL, 0, &out) == FLOW_INVALID);
    CHECK(flow(&slot, 0, NULL) == FLOW_INVALID && slot == p[0]);
    out.value = p[0];
    CHECK(flow(&out.value, 0, &out) == FLOW_INVALID && out.value == p[0]);
    slot = -1;
    CHECK(flow(&slot, 0, &out) == FLOW_INVALID && slot == -1);
    slot = INT32_MAX;
    CHECK(flow(&slot, 0, &out) == FLOW_INVALID && slot == INT32_MAX);
    CHECK(close(p[0]) == 0 && close(p[1]) == 0);
    const unsigned char bytes[] = {0xff, 0xfe, 0xfd, 0x44};
    for (int n = 0; n <= 4; ++n) {
        CHECK(pipe(p) == 0 && fcntl(p[0], F_SETFL, O_NONBLOCK) == 0);
        if (n) CHECK(write(p[1], bytes, (size_t)n) == n);
        CHECK(close(p[1]) == 0);
        slot = p[0];
        int status = flow(&slot, 10, &out);
        CHECK(slot == -1 && out.cleanup == 0);
        CHECK(fcntl(p[0], F_GETFD) == -1 && errno == EBADF);
        if (n == 0) CHECK(status == FLOW_OK && out.value == -1 && out.detail == 0);
        if (n == 1 || n == 2) CHECK(status == FLOW_SHORT && out.value == 0 && out.detail == n);
        if (n >= 3) CHECK(status == FLOW_OK && out.value == 0xfffefd && out.detail == 0);
    }
    return 0;
}
