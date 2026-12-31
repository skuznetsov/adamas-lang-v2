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
        fprintf(stderr, "pair_into:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

#define CHECK_NO_HEAP() CHECK(heap_peak_requests() == 0 && heap_peak_allocations() == 0 && \
                             heap_peak_releases() == 0 && heap_peak_bytes() == 0 && \
                             heap_peak_live_bytes() == 0)

int main(void)
{
    struct pair_into_result out = {0};
    int status;

    alarm(10);
    for (int mode = 0; mode < 6; ++mode) {
        heap_peak_begin();
        status = pair_into(mode, &out);
        heap_peak_end();
        CHECK(status == 0 && out.detail == 0 && out.cleanup == 0 && out.value == (mode < 4 ? 10 + mode : 16 + mode));
        CHECK_NO_HEAP();
    }
    return 0;
}
