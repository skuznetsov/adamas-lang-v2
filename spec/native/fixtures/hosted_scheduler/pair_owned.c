#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern void heap_peak_begin(void);
extern void heap_peak_end(void);
extern uint64_t heap_peak_live_bytes(void);
extern uint64_t heap_peak_bytes(void);
extern uint64_t heap_peak_allocations(void);
extern uint64_t heap_peak_releases(void);
extern uint64_t heap_peak_requests(void);
extern void heap_peak_fail_on_request(uint64_t request);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "pair_owned:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

#define CHECK_STATS(requests, allocations, releases, peak, live) \
    CHECK(heap_peak_requests() == (requests) && heap_peak_allocations() == (allocations) && \
          heap_peak_releases() == (releases) && heap_peak_bytes() == (peak) && \
          heap_peak_live_bytes() == (live))

int main(void)
{
    struct pair_owned_result out = {0};
    int status;

    alarm(10);
    for (int choice = 0; choice < 4; ++choice) {
        uint64_t bytes = choice == 0 ? 3 : choice == 1 ? 2 : choice == 2 ? 1 : 4;
        heap_peak_begin();
        status = pair_owned(0, choice, &out);
        heap_peak_end();
        CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == 10 + choice);
        CHECK_STATS(1, 1, 1, bytes, 0);
    }

    heap_peak_begin();
    status = pair_owned(1, 0, &out);
    heap_peak_end();
    CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == 20);
    CHECK_STATS(1, 1, 1, 3, 0);

    heap_peak_begin();
    status = pair_owned(2, 0, &out);
    heap_peak_end();
    CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == 21);
    CHECK_STATS(1, 1, 1, 4, 0);

    heap_peak_begin();
    heap_peak_fail_on_request(1);
    status = pair_owned(0, 0, &out);
    heap_peak_end();
    CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == -1003);
    CHECK_STATS(1, 0, 0, 0, 0);

    heap_peak_begin();
    heap_peak_fail_on_request(1);
    status = pair_owned(1, 0, &out);
    heap_peak_end();
    CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == -1003);
    CHECK_STATS(1, 0, 0, 0, 0);
    return 0;
}
