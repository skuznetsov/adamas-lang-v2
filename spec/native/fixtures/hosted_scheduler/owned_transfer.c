#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t owned_heap_allocations(void);
extern uint64_t owned_heap_releases(void);

extern void owned_heap_fail_request(int32_t size);
extern uint64_t owned_heap_failures(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "owned_transfer mode %d line %d: %s\n", mode, __LINE__, #e); _exit(1); } } while (0)

static void run(int mode, int expected, uint64_t count)
{
    int p[2];
    CHECK(!pipe(p) && !fcntl(p[0], F_SETFL, O_NONBLOCK));
    unsigned char input[] = {0xd5, 0x4b};
    CHECK(write(p[1], input, 2) == 2 && !close(p[1]));
    struct owned_transfer_result out = {0};
    int32_t feed = p[0];
    uint64_t before = owned_heap_allocations(), freed = owned_heap_releases();
    uint64_t failures = owned_heap_failures();
    if (mode == 4) owned_heap_fail_request(5);
    int status = owned_transfer(&feed, mode, &out);
    CHECK(owned_heap_allocations() == before + count && owned_heap_releases() == freed + count);
    CHECK(owned_heap_failures() == failures + (mode == 4));
    CHECK(feed == -1 && !out.cleanup);
    CHECK(fcntl(p[0], F_GETFD) == -1 && errno == EBADF);
    if (mode == 2) {
        CHECK(status == OWNED_TRANSFER_LIMIT);
    } else {
        CHECK(status == OWNED_TRANSFER_OK && !out.detail && out.value == expected);
    }
}

int main(void)
{
    alarm(12);
    run(0, 0xd54b + 12, 2);
    run(1, 7, 2);
    run(2, 0, 1);
    run(3, 70, 70);
    run(4, 0xd54b + 5, 1);
    return 0;
}
