#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

extern uint64_t owned_heap_allocations(void), owned_heap_releases(void), owned_heap_live(void);
extern void owned_heap_fail_request(int32_t);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "partial mode %d line %d: %s\n", mode, __LINE__, #e); _exit(1); } } while (0)

static void run(int mode, int value)
{
    struct partial_result out = {0};
    uint64_t a = owned_heap_allocations(), f = owned_heap_releases(), live = owned_heap_live();
    if (mode == 4) owned_heap_fail_request(23);
    int status = partial(mode, &out);
    CHECK(owned_heap_allocations() == a + (mode != 4));
    CHECK(owned_heap_releases() == f + (mode != 4));
    CHECK(owned_heap_live() == live && !out.cleanup);
    if (mode == 3 || mode == 7) {
        CHECK(status == PARTIAL_OVERFLOW);
    } else {
        CHECK(status == PARTIAL_OK && out.value == value);
    }
}

int main(void)
{
    alarm(15);
    for (int i = 0; i < 8; ++i) {
        run(0, 53);
        run(1, -17);
        run(2, 20);
        run(3, 0);
        run(4, -1);
        run(5, -17);
        run(6, 20);
        run(7, 0);
    }
    return 0;
}
