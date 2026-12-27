/* Only this test executable supplies read and close. Check each syscall,
 * including the transferred slot, the remaining count and the buffer offset. */
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>

static int32_t slot;
static int owned, spare, scenario, calls, closes, invalid;
static unsigned char *base;

ssize_t read(int fd, void *buffer, size_t length)
{
    unsigned char *p = (unsigned char *)buffer;
    if (slot != -1 || fd != owned || closes != 0 || calls > 5) {
        _exit(90);
    }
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
        if (length != 3 || p != base + 1) _exit(93);
        if (scenario == 2 || scenario == 7) return 0;
        p[0] = 0x02;
        p[1] = 0x03;
        p[2] = 0xf4;
        return 3;
    case 3:
        if (length != 4) _exit(94);
        if (scenario != 3) return 0;
        base = p;
        p[0] = 0x55;
        p[1] = 0x66;
        return 2;
    case 4:
        if (length != 2 || p != base + 2) _exit(95);
        errno = EIO;
        return -1;
    default:
        _exit(96);
    }
}

int close(int fd)
{
    if (slot != -1 || fd != owned || ++closes != 1) _exit(97);
    /* Replace the open file at exactly this number before reporting EINTR.
     * Retrying would close someone else's descriptor. */
    if (dup2(spare, fd) != fd) invalid = 1;
    if (scenario == 0 || scenario == 2) return 0;
    errno = EINTR;
    return -1;
}

static int check(int which, int mode, int expected, int expected_reads)
{
    scenario = which;
    calls = closes = 0;
    owned = open("/dev/null", O_RDONLY);
    if (owned < 0) return 1;
    slot = owned;
    const int32_t result = consume_stream(&slot, mode);
    /* A second transfer through the consumed slot must leave the replacement alone. */
    if (consume_stream(&slot, 0) != -101) return 1;
    return invalid || result != expected || calls != expected_reads || closes != 1 ||
           slot != -1 || fcntl(owned, F_GETFD) < 0;
}

int main(void)
{
    alarm(10);
    spare = open("/dev/null", O_RDONLY);
    if (spare < 0) return 1;
    if (check(0, 5, 0x8102 + 0x03f4, 4)) return 2;
    if (check(1, 2, -2000 - EINTR, 0)) return 3;
    if (check(2, 0, -201, 3)) return 4;
    if (check(3, 0, -3000 - EIO * 100 - EINTR - 2 * 10000, 5)) return 5;
    if (check(4, 1, -2000 - EINTR, 3)) return 6;
    if (check(5, 0, -2000 - EINTR, 4)) return 7;
    if (check(6, 3, -4000 - 404 * 100 - EINTR, 3)) return 8;
    if (check(7, 0, -5000 - 100 - EINTR, 3)) return 9;
    if (check(8, 4, -2000 - EINTR, 3)) return 10;
    return 0;
}
