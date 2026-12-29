#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <dlfcn.h>
#include <sys/event.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "direct:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
static int victim = -1, spare = -1, calls, close_errno;
static int queue = -1;
int kqueue(void)
{
    int (*create)(void) = dlsym(RTLD_NEXT, "kqueue");
    CHECK(create && queue < 0);
    return queue = create();
}
int close(int fd)
{
    if (queue >= 0 && fd == queue) {
        int (*release)(int) = dlsym(RTLD_NEXT, "close");
        CHECK(release);
        queue = -1;
        return release(fd);
    }
    /* Replace the consumed number atomically to catch a second close. */
    if (fd != victim || ++calls != 1 || dup2(spare, fd) != fd) _exit(90);
    if (close_errno) { errno = close_errno; return -1; }
    return 0;
}
int main(void)
{
    alarm(10);
    spare = open("/dev/null", O_RDONLY);
    CHECK(spare >= 0);
    struct flow_result out = {0};
    int p[2];
    CHECK(pipe(p) == 0);
    int32_t slot = p[0];
    CHECK(flow(&slot, 0, &out) == FLOW_INVALID && slot == p[0] && calls == 0);
    CHECK(flow(NULL, 0, &out) == FLOW_INVALID);
    CHECK(flow(&slot, 0, NULL) == FLOW_INVALID && slot == p[0]);
    out.value = p[0];
    CHECK(flow(&out.value, 0, &out) == FLOW_INVALID && out.value == p[0]);
    slot = -1;
    CHECK(flow(&slot, 0, &out) == FLOW_INVALID && slot == -1);
    slot = INT32_MAX;
    CHECK(flow(&slot, 0, &out) == FLOW_INVALID && slot == INT32_MAX && calls == 0);
    CHECK(dup2(spare, p[0]) == p[0] && dup2(spare, p[1]) == p[1]);
    const unsigned char bytes[] = {0xff, 0xfe, 0xfd, 0x44};
    for (int n = 0; n <= 4; ++n) {
        CHECK(pipe(p) == 0);
        int flags = fcntl(p[0], F_GETFL);
        CHECK(flags >= 0 && fcntl(p[0], F_SETFL, flags | O_NONBLOCK) == 0);
        if (n) CHECK(write(p[1], bytes, (size_t)n) == n);
        CHECK(dup2(spare, p[1]) == p[1]);
        victim = p[0]; calls = 0; close_errno = (n == 2 ? EINTR : 0);
        slot = p[0];
        out.value = out.detail = out.cleanup = -99;
        int status = flow(&slot, 10, &out);
        CHECK(queue == -1 && slot == -1 && calls == 1 && fcntl(victim, F_GETFD) >= 0);
        if (n == 0) CHECK(status == FLOW_OK && out.value == -1 && out.detail == 0 && out.cleanup == 0);
        if (n == 1) CHECK(status == FLOW_SHORT && out.value == 0 && out.detail == 1 && out.cleanup == 0);
        if (n == 2) CHECK(status == FLOW_SHORT && out.value == 0 && out.detail == 2 && out.cleanup == EINTR);
        if (n >= 3) CHECK(status == FLOW_OK && out.value == 0xfffefd && out.detail == 0 && out.cleanup == 0);
        CHECK(dup2(spare, victim) == victim);
    }
    CHECK(pipe(p) == 0);
    CHECK(fcntl(p[0], F_SETFL, O_NONBLOCK) == 0 && write(p[1], bytes, 3) == 3);
    victim = p[0]; calls = 0; close_errno = EIO; slot = p[0];
    CHECK(flow(&slot, 0, &out) == FLOW_CLOSE && slot == -1 && calls == 1);
    CHECK(queue == -1 && out.value == 0 && out.cleanup == EIO && fcntl(victim, F_GETFD) >= 0);
    return 0;
}
