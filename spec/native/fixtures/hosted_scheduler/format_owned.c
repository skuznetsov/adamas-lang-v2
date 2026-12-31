#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern void heap_peak_begin(void);
extern void heap_peak_end(void);
extern void heap_peak_fail_on_request(uint64_t request);
extern uint64_t heap_peak_live_bytes(void);
extern uint64_t heap_peak_bytes(void);
extern uint64_t heap_peak_allocations(void);
extern uint64_t heap_peak_releases(void);
extern uint64_t heap_peak_requests(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "format_owned:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

#define CHECK_STATS(requests, allocations, releases, peak, live) \
    CHECK(heap_peak_requests() == (requests) && heap_peak_allocations() == (allocations) && \
          heap_peak_releases() == (releases) && heap_peak_bytes() == (peak) && \
          heap_peak_live_bytes() == (live))

int main(void)
{
    struct format_owned_result out = {0};

    alarm(10);
    heap_peak_begin();
    CHECK(format_owned(0, &out) == 0 && out.value == 10 && out.detail == 0 && out.cleanup == 0);
    heap_peak_end();
    CHECK_STATS(1, 1, 1, 4, 0);

    heap_peak_begin();
    CHECK(format_owned(1, &out) == 0 && out.value == 20 && out.detail == 0 && out.cleanup == 0);
    heap_peak_end();
    CHECK_STATS(1, 1, 1, 10, 0);

    heap_peak_begin();
    CHECK(format_owned(2, &out) == 0 && out.value == 30 && out.detail == 0 && out.cleanup == 0);
    heap_peak_end();
    CHECK_STATS(1, 1, 1, 1, 0);

    heap_peak_begin();
    heap_peak_fail_on_request(1);
    CHECK(format_owned(0, &out) == 0 && out.value == -1004 && out.detail == 0 && out.cleanup == 0);
    heap_peak_end();
    CHECK_STATS(1, 0, 0, 0, 0);
    heap_peak_begin();
    heap_peak_fail_on_request(1);
    CHECK(format_owned(2, &out) == 0 && out.value == -1001 && out.detail == 0 && out.cleanup == 0);
    heap_peak_end();
    CHECK_STATS(1, 0, 0, 0, 0);

    heap_peak_begin();
    heap_peak_fail_on_request(1);
    CHECK(format_owned(3, &out) == 0 && out.value == 333 && out.detail == 0 && out.cleanup == 0);
    heap_peak_end();
    CHECK_STATS(2, 1, 1, 3, 0);
    return 0;
}
