/* Drive the existing frame decoder through a real nonblocking socket,
 * suspending after every byte of both the header and the payload. */
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

static int check(const unsigned char *bytes, size_t size, int32_t expected)
{
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) ||
        fcntl(pair[0], F_SETFL, O_NONBLOCK)) return 1;
    struct consume_frames_state state = {{0}};
    int32_t slot = pair[0], out = 99;
    if (consume_frames(&state, CONSUME_FRAMES_START, &slot, &out) != CONSUME_FRAMES_PENDING ||
        slot != -1 || out != 99) return 2;
    for (size_t i = 0; i < size; ++i) {
        if (write(pair[1], bytes + i, 1) != 1 ||
            consume_frames(&state, CONSUME_FRAMES_RESUME, NULL, &out) != CONSUME_FRAMES_PENDING ||
            out != 99) return 3;
    }
    if (close(pair[1]) ||
        consume_frames(&state, CONSUME_FRAMES_RESUME, NULL, &out) != CONSUME_FRAMES_DONE ||
        out != expected || fcntl(pair[0], F_GETFD) != -1 || errno != EBADF) return 4;
    return 0;
}

int main(void)
{
    alarm(10);
    const unsigned char frames[] = {
        0xff, 0xff, 0, 0,  0, 2, 0, 3, 0xff, 0, 0x81,  1, 0, 0, 1, 7
    };
    const int32_t expected[] = {
        0, -1, -1, -1, 65535, -1, -1, -1, -2, -2, -2, 385, -1, -1, -1, -2, 648
    };
    for (size_t i = 0; i <= sizeof(frames); ++i) {
        int status = check(frames, i, expected[i]);
        if (status) return 10 * status + (int)i;
    }
    return 0;
}
