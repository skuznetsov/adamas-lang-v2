/* One job per truncation point. No per-byte host scheduling. */
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void)
{
    alarm(10);
    const unsigned char frames[] = {
        0xff, 0xff, 0, 0,  0, 2, 0, 3, 0xff, 0, 0x81,  1, 0, 0, 1, 7
    };
    const int32_t expected[] = {
        0, -1, -1, -1, 65535, -1, -1, -1, -2, -2, -2, 385, -1, -1, -1, -2, 648
    };
    enum { COUNT = sizeof(frames) + 1 };
    struct consume_frames_task tasks[COUNT] = {0};
    int fds[COUNT];
    for (int i = 0; i < COUNT; ++i) {
        int pair[2];
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) ||
            fcntl(pair[0], F_SETFL, O_NONBLOCK) ||
            write(pair[1], frames, (size_t)i) != i || close(pair[1])) return 1;
        tasks[i].slot = fds[i] = pair[0];
    }
    if (consume_frames_run(tasks, COUNT, -1) != CONSUME_FRAMES_DONE) return 2;
    for (int i = 0; i < COUNT; ++i) {
        if (tasks[i].status != CONSUME_FRAMES_DONE || tasks[i].slot != -1 ||
            tasks[i].result != expected[i] || fcntl(fds[i], F_GETFD) >= 0 ||
            errno != EBADF) return 10 + i;
    }
    return 0;
}
