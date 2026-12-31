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
extern int heap_peak_overflowed(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "heap_peak:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

int main(void)
{
    struct heap_peak_result out = {0};
    alarm(12);
    heap_peak_begin();
    int status = heap_peak(&out);
    heap_peak_end();

    uint64_t peak = heap_peak_bytes();
    uint64_t allocations = heap_peak_allocations();
    uint64_t releases = heap_peak_releases();
    uint64_t live = heap_peak_live_bytes();
    CHECK(status == HEAP_PEAK_OK && out.value == 63 && !out.detail && !out.cleanup);
    CHECK(!heap_peak_overflowed());
    CHECK(peak == 56 && allocations == 3 && releases == 3 && live == 0);
    printf("%llu %llu %llu %llu\n", (unsigned long long)peak,
           (unsigned long long)allocations, (unsigned long long)releases,
           (unsigned long long)live);
    return 0;
}
