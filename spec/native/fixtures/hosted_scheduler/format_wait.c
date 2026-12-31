#include "scalar_export.h"
#include <stddef.h>
#include <stdint.h>

extern void heap_peak_begin(void);
extern void heap_peak_end(void);
extern void heap_peak_expect_release(const unsigned char *, size_t);
extern int heap_peak_matched_release(void);
extern uint64_t heap_peak_live_bytes(void);
extern uint64_t heap_peak_releases(void);
extern uint64_t heap_peak_requests(void);

int main(void)
{
    struct format_wait_result out;
    for (int mode = 0; mode <= 1; ++mode) {
        heap_peak_begin();
        heap_peak_expect_release((const unsigned char *)"abcd", 4);
        int status = format_wait(mode, &out);
        heap_peak_end();
        if (status || out.value != 42 || out.detail || out.cleanup) return 1;
        if (heap_peak_requests() != (uint64_t)mode || heap_peak_releases() != (uint64_t)mode ||
            heap_peak_live_bytes() || heap_peak_matched_release() != mode) return 2;
    }
    return 0;
}
