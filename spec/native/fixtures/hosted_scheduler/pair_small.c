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

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "pair_small:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

int main(void)
{
    struct pair_small_result out = {0};
    int status;

    alarm(10);
    for (int mode = 0; mode < 2; ++mode) {
        heap_peak_begin();
        status = pair_small(mode, &out);
        heap_peak_end();
        CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == 30 + mode);
        CHECK(heap_peak_requests() == 1 && heap_peak_allocations() == 1 && heap_peak_releases() == 1 &&
              heap_peak_bytes() == 2 && heap_peak_live_bytes() == 0);
    }
    return 0;
}
