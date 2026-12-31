#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern void heap_peak_begin(void);
extern void heap_peak_expect_release(const unsigned char *, size_t);
extern int heap_peak_matched_release(void);
extern void heap_peak_end(void);
extern uint64_t heap_peak_live_bytes(void);
extern uint64_t heap_peak_bytes(void);
extern uint64_t heap_peak_allocations(void);
extern uint64_t heap_peak_releases(void);
extern uint64_t heap_peak_requests(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "format_small:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

int main(void)
{
    struct format_small_result out = {0};

    alarm(10);
    for (int reuse = 0; reuse <= 1; ++reuse) {
        heap_peak_begin();
        /* The prefix is inaccessible after TooSmall. Inspect its backing
         * storage immediately before free, including the old tail on reuse. */
        heap_peak_expect_release((const unsigned char *)(reuse ? "\xc3\xa9" "cd" : "abcd"), 4);
        CHECK(format_small(reuse, &out) == 0 && out.value == (reuse ? 30 : 20) && !out.detail && !out.cleanup);
        heap_peak_end();
        CHECK(heap_peak_matched_release());
        CHECK(heap_peak_requests() == 1 && heap_peak_allocations() == 1 &&
              heap_peak_releases() == 1 && heap_peak_bytes() == 4 && heap_peak_live_bytes() == 0);
    }
    return 0;
}
