#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

enum { TRACE_ALLOC = 1, TRACE_FREE = 2 };

extern void multi_owner_trace_reset(void);
extern void multi_owner_fail_request(size_t requested);
extern size_t multi_owner_trace_count(void);
extern int multi_owner_trace_get(size_t index, int *kind, uintptr_t *pointer, size_t *requested);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "multi_owner_lifetime:%d: %s\n", __LINE__, #test); \
        _exit(1); \
    } \
} while (0)

static void expect_event(size_t index, int expected_kind, uintptr_t expected_pointer, size_t expected_size)
{
    int kind = 0;
    uintptr_t pointer = 0;
    size_t requested = 0;
    CHECK(multi_owner_trace_get(index, &kind, &pointer, &requested));
    CHECK(kind == expected_kind && pointer == expected_pointer && requested == expected_size);
}

static void run(int mode, int expected, int newest)
{
    struct multi_owner_lifetime_result out = {0};
    int kind;
    uintptr_t first, second;
    size_t requested;

    multi_owner_trace_reset();
    if (mode == 2) multi_owner_fail_request(17);
    int status = multi_owner_lifetime(mode, &out);
    CHECK(!out.cleanup);
    if (mode == 5) {
        CHECK(status == MULTI_OWNER_LIFETIME_LIMIT);
    } else {
        CHECK(!status && out.value == expected && !out.detail);
    }
    CHECK(multi_owner_trace_count() == (mode == 2 ? 3 : 4));
    CHECK(multi_owner_trace_get(0, &kind, &first, &requested));
    CHECK(kind == TRACE_ALLOC && first && requested == 11);
    if (mode == 2) {
        expect_event(1, TRACE_ALLOC, 0, 17);
        expect_event(2, TRACE_FREE, first, 11);
        return;
    }
    CHECK(multi_owner_trace_get(1, &kind, &second, &requested));
    CHECK(kind == TRACE_ALLOC && second && second != first && requested == 17);
    expect_event(newest == 11 ? 2 : 3, TRACE_FREE, first, 11);
    expect_event(newest == 17 ? 2 : 3, TRACE_FREE, second, 17);
}

int main(void)
{
    alarm(10);
    run(0, -29, 11);  /* error while evaluating the third argument */
    run(1, 1711, 17); /* successful extraction of the first field */
    run(2, -217, 11); /* second allocation fails */
    run(3, 20, 11);   /* cancelled while constructing */
    run(4, 28, 11);   /* cancelled after the handoff */
    run(5, 0, 11);    /* failed admission keeps both owners in the parent */
    return 0;
}
