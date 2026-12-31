#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "fragment_offset:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static void write_all(int fd, const char *p, size_t n)
{
    while (n) {
        ssize_t k = write(fd, p, n);
        if (k < 0 && errno == EINTR) continue;
        CHECK(k > 0);
        n -= (size_t)k;
        p += k;
    }
}

/* Cross INT32_MAX without a large fixture or a seekable descriptor.
 * Only the diagnostic offset saturates. The quote still has to fail. */
int main(void)
{
    alarm(120);
    int fds[2];
    CHECK(!pipe(fds) && !fcntl(fds[0], F_SETFL, O_NONBLOCK));
    pid_t pid = fork();
    CHECK(pid >= 0);
    if (!pid) {
        close(fds[0]);
        char block[65536];
        memset(block, 'A', sizeof(block));
        for (int i = 0; i < 32768; ++i) write_all(fds[1], block, sizeof(block));
        write_all(fds[1], "more\"", 5);
        close(fds[1]);
        _exit(0);
    }
    close(fds[1]);
    struct fragment_offset_result out = {0};
    uint64_t a = heap_observed_allocations(), b = heap_observed_releases();
    int rc = fragment_offset(&fds[0], &out);
    CHECK(heap_observed_allocations() == a && heap_observed_releases() == b);
    int status = -1;
    CHECK(waitpid(pid, &status, 0) == pid && status == 0);
    CHECK(rc == FRAGMENT_OFFSET_OK && fds[0] == -1 && !out.detail && !out.cleanup);
    CHECK(out.value == INT32_MAX);
    return 0;
}
