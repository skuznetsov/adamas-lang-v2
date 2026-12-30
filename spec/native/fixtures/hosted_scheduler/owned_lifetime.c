#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "owned_lifetime mode %d line %d: %s\n", mode, __LINE__, #e); _exit(1); } } while (0)

static void run(int mode, int n, int expected)
{
    int src[2], dst[2];
    unsigned char bytes[8193];
    memset(bytes, 0x9d, sizeof(bytes));
    bytes[0] = 0xa1;
    bytes[1] = 0xfe;
    CHECK(!pipe(src) && !pipe(dst));
    CHECK(!fcntl(src[0], F_SETFL, O_NONBLOCK) && !fcntl(dst[1], F_SETFL, O_NONBLOCK));
    if (n) CHECK(write(src[1], bytes, n) == n);
    if (mode != 1) CHECK(!close(src[1]));
    int monitor = dup(src[0]);
    CHECK(monitor >= 0);
    if (mode == 2) {
        /* Park the writer with a live view. The pipe stays full until return. */
        while (write(dst[1], bytes, 4096) > 0) {}
        while (write(dst[1], bytes, 1) > 0) {}
        CHECK(errno == EAGAIN);
    }
    struct owned_lifetime_result out = {0};
    int32_t feed = src[0], sink = dst[1];
    uint64_t before = heap_observed_allocations(), freed = heap_observed_releases();
    int status = owned_lifetime(&feed, &sink, mode, &out);
    CHECK(heap_observed_allocations() == before + 1 && heap_observed_releases() == freed + 1);
    CHECK(feed == -1 && sink == -1 && !out.cleanup);
    if (mode == 3 || mode == 7) {
        CHECK(status == OWNED_LIFETIME_INVALID);
        if (mode == 3) CHECK(out.detail == 3);
    } else {
        CHECK(status == OWNED_LIFETIME_OK && !out.detail && out.value == expected);
    }
    if (mode == 1) CHECK(!close(src[1]));
    /* A cancelled exact read consumed its one available byte before parking. */
    CHECK(read(monitor, bytes, 1) == 0);
    CHECK(!close(monitor) && !close(dst[0]));
}

int main(void)
{
    alarm(15);
    run(0, 3, 0xfe9d);
    run(0, 0, -300);
    run(0, 2, -398);
    run(1, 1, 501);
    run(2, 3, 502);
    run(3, 3, 0);
    run(4, 2, 0xa1fe);
    run(5, 2, 200 + 0xfe);
    run(6, 3, -397);
    run(7, 3, 0);
    return 0;
}
