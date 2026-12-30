/* Script read/close only in this executable. Every return to the host has
 * a fixed syscall budget and an independently checked destination offset. */
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

enum scenario { COMPLETE, SHORT, IO_ERROR, END_CLOSE, SHORT_CLOSE, IO_CLOSE, CANCEL_CLOSE };
static enum scenario scenario;
static int owned, spare, calls, closes;
static int32_t slot;
static unsigned char *base;
static struct pump_state *active;

ssize_t read(int fd, void *buffer, size_t length)
{
    unsigned char *p = buffer;
    if (slot != -1 || fd != owned || closes != 0) _exit(90);
    switch (calls++) {
    case 0:
        if (length != 4) _exit(91);
        base = p;
        p[0] = 0x81;
        return 1;
    case 1:
        if (length != 3 || p != base + 1) _exit(92);
        errno = EINTR;
        return -1;
    case 2:
    case 3:
        if (length != 3 || p != base + 1) _exit(93);
        errno = EAGAIN;
        return -1;
    case 4:
        if (length != 3 || p != base + 1) _exit(94);
        p[0] = 0x02;
        p[1] = 0x03;
        return 2;
    case 5:
        if (length != 1 || p != base + 3) _exit(95);
        errno = EWOULDBLOCK;
        return -1;
    case 6:
        if (length != 1 || p != base + 3) _exit(96);
        if (scenario == SHORT || scenario == SHORT_CLOSE) return 0;
        if (scenario == IO_ERROR || scenario == IO_CLOSE) {
            errno = EIO;
            return -1;
        }
        p[0] = 0xf4;
        return 1;
    case 7:
        if (length != 4 || p != base) _exit(97);
        return 0;
    default:
        _exit(98);
    }
}

int close(int fd)
{
    int32_t out = 42;
    if (slot != -1 || fd != owned || ++closes != 1) _exit(99);
    /* Replace the open file before a failed close. A reentrant cancellation
     * and later host calls must leave the replacement open. */
    if (dup2(spare, fd) != fd ||
        pump(active, PUMP_CANCEL, NULL, &out) != PUMP_INVALID || out != 42) _exit(100);
    if (scenario < END_CLOSE) return 0;
    errno = EINTR;
    return -1;
}

static int check(enum scenario which, int expected)
{
    struct pump_state state = {{0}};
    int32_t out = 42;
    scenario = which;
    active = &state;
    calls = closes = 0;
    slot = owned = open("/dev/null", O_RDONLY | O_NONBLOCK);
    if (owned <= STDERR_FILENO) return 1;
    if (pump(&state, PUMP_CANCEL, NULL, &out) != PUMP_INVALID || calls || closes) return 2;
    if (pump(&state, PUMP_START, &slot, &out) != PUMP_PENDING || calls != 3 ||
        slot != -1 || out != 42 || closes || fcntl(owned, F_GETFD) < 0) return 3;
    if (pump(&state, PUMP_RESUME, NULL, &out) != PUMP_PENDING || calls != 4 ||
        out != 42 || closes) return 4;
    if (pump(&state, PUMP_RESUME, NULL, &out) != PUMP_PENDING || calls != 6 ||
        out != 42 || closes) return 5;
    int cancel = which == CANCEL_CLOSE;
    int reads = cancel ? 6 : (which == COMPLETE || which == END_CLOSE ? 8 : 7);
    if (pump(&state, cancel ? PUMP_CANCEL : PUMP_RESUME, NULL, &out) !=
        (cancel ? PUMP_CLOSE_FAILED : PUMP_DONE) || out != expected) return 6;
    if (pump(&state, PUMP_CANCEL, NULL, &out) != PUMP_INVALID ||
        pump(&state, PUMP_RESUME, NULL, &out) != PUMP_INVALID ||
        out != expected || calls != reads || closes != 1 || fcntl(owned, F_GETFD) < 0) return 7;
    return 0;
}

int main(void)
{
    alarm(10);
    spare = open("/dev/null", O_RDONLY);
    if (spare < 0) return 1;
    if (check(COMPLETE, 0x8102 + 0x03f4)) return 2;
    if (check(SHORT, -203)) return 3;
    if (check(IO_ERROR, -1000 - EIO * 10 - 3)) return 4;
    if (check(END_CLOSE, -2000 - EINTR)) return 5;
    if (check(SHORT_CLOSE, -5000 - 300 - EINTR)) return 6;
    if (check(IO_CLOSE, -3000 - EIO * 100 - EINTR - 30000)) return 7;
    if (check(CANCEL_CLOSE, EINTR)) return 8;
    return 0;
}
