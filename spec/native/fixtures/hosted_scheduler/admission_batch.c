#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <unistd.h>

static int pipes[4][2], attempts, prefix;
static int32_t slots[4];

/* The host still owns every slot, including through interrupted probes. */
int poll(struct pollfd *fds, nfds_t n, int timeout)
{
    if (timeout || n != (prefix ? 1 : 4)) abort();
    for (int i = 0; i < 4; ++i)
        if (slots[i] != pipes[i][0]) abort();
    for (nfds_t i = 0; i < n; ++i) {
        int slot = prefix ? attempts : (int)i;
        if (slot >= 4 || fds[i].fd != slots[slot] ||
            fds[i].events != POLLIN || fds[i].revents) abort();
    }
    ++attempts;
    if (prefix) {
        if (attempts == 1) return 0;
        fds[0].revents = POLLNVAL;
        return 1;
    }
    if (attempts == 1) {
        for (nfds_t i = 0; i < n; ++i) fds[i].revents = POLLNVAL;
        errno = EINTR;
        return -1;
    }
    if (attempts == 2) {
        fds[3].revents = POLLNVAL;
        return 1;
    }
    return 0;
}

static int run(struct batch_result *out)
{
    return batch(slots, slots + 1, 5, slots + 2, slots + 3, out);
}

int main(void)
{
    alarm(10);
    struct batch_result out = {0};
    for (int i = 0; i < 4; ++i) {
        if (pipe(pipes[i]) || write(pipes[i][1], "\x01", 1) != 1) return 1;
        slots[i] = pipes[i][0];
        if (i != 3 && fcntl(slots[i], F_SETFL, O_NONBLOCK)) return 2;
    }
    /* Slot 3 blocks. The earlier invalid watch at slot 1 takes priority. */
    prefix = 1;
    if (run(&out) != BATCH_INVALID || attempts != 2 || out.detail != EBADF ||
        out.value || out.cleanup) return 3;
    if (fcntl(slots[3], F_SETFL, O_NONBLOCK)) return 4;
    prefix = attempts = 0;
    if (run(&out) != BATCH_INVALID || attempts != 2 || out.detail != EBADF ||
        out.value || out.cleanup) return 5;
    /* A new call sees all original data. It needs just one probe. */
    if (run(&out) != BATCH_OK || attempts != 3 || out.value != 9 ||
        out.detail || out.cleanup) return 6;
    for (int i = 0; i < 4; ++i)
        if (slots[i] != -1 || close(pipes[i][1])) return 7;
    return 0;
}
