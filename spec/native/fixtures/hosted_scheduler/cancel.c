#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <dlfcn.h>
#include <sys/event.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "cancel:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
static int victim = -1, spare = -1, calls;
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
    if (fd != victim || ++calls != 1 || dup2(spare, fd) != fd) _exit(90);
    return 0;
}
int main(void)
{
    alarm(10);
    spare = open("/dev/null", O_RDONLY);
    CHECK(spare >= 0);
    for (int i = 0; i < 2; ++i) {
        int p[2], remaining = -1;
        CHECK(pipe(p) == 0);
        CHECK(fcntl(p[0], F_SETFL, O_NONBLOCK) == 0 && write(p[1], "x", 1) == 1);
        int monitor = dup(p[0]);
        CHECK(monitor >= 0);
        victim = p[0]; calls = 0;
        int32_t slot = p[0];
        struct flow_result out = {0};
        int status = flow(&slot, i ? -1 : 42, &out);
        CHECK(queue == -1 && slot == -1 && calls == 1 && fcntl(victim, F_GETFD) >= 0);
        CHECK(ioctl(monitor, FIONREAD, &remaining) == 0 && remaining == 0);
        CHECK(out.cleanup == 0);
        if (i) CHECK(status == FLOW_CANCELLED && out.value == 0);
        else CHECK(status == FLOW_OK && out.value == 42 && out.detail == 0);
        CHECK(dup2(spare, monitor) == monitor && dup2(spare, p[1]) == p[1]);
    }
    return 0;
}
