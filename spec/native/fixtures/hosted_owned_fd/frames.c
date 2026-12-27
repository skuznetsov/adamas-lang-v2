#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

static int check(const unsigned char *bytes, size_t size, int32_t expected)
{
    FILE *file = tmpfile();
    if (!file || fwrite(bytes, 1, size, file) != size || fseek(file, 0, SEEK_SET) != 0) return 1;
    const int fd = dup(fileno(file));
    if (fclose(file) != 0 || fd < 0) return 2;
    int32_t slot = fd;
    const int32_t result = consume_frames(&slot);
    if (slot != -1 || fcntl(fd, F_GETFD) != -1 || errno != EBADF || result != expected) {
        fprintf(stderr, "frame input %zu: slot %d, result %d, expected %d\n", size, slot, result, expected);
        return 3;
    }
    return 0;
}

int main(void)
{
    alarm(15);
    /* A zero-length frame, a payload containing a zero, then another header. */
    const unsigned char frames[] = {
        0xff, 0xff, 0, 0,  0, 2, 0, 3, 0xff, 0, 0x81,  1, 0, 0, 1, 7
    };
    const int32_t expected[] = {
        0, -1, -1, -1, 65535, -1, -1, -1, -2, -2, -2, 385, -1, -1, -1, -2, 648
    };
    for (size_t i = 0; i <= sizeof(frames); ++i) {
        if (check(frames, i, expected[i])) return 1;
    }
    static unsigned char largest[4 + 65535] = {0x12, 0x34, 0xff, 0xff};
    largest[4] = 0x80;
    largest[sizeof(largest) - 1] = 0xff;
    if (check(largest, sizeof(largest) - 1, -2)) return 2;
    if (check(largest, sizeof(largest), 0x1234 + 0x80 + 0xff)) return 3;
    return 0;
}
