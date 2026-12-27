#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "deadlines_noalloc:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
int main(void)
{
    alarm(10);
    const int modes[] = {0, 1, 2, 8};
    for (unsigned i = 0; i < sizeof(modes) / sizeof(modes[0]); ++i) {
        struct timing_result out = {0};
        uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        CHECK(timing(modes[i], &out) == TIMING_OK);
        CHECK(out.value == 42 && !out.detail && !out.cleanup);
        if (modes[i] < 3) CHECK(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start >= 9000000);
    }
    return 0;
}
