#ifndef AD_LINUX_WITNESS_CLOCK_COMPAT_H
#define AD_LINUX_WITNESS_CLOCK_COMPAT_H
#include <stdint.h>
#include <time.h>

/* The existing portable clients use Darwin's nanosecond clock spelling. */
static inline uint64_t ad_witness_clock_ns(clockid_t clock)
{
    struct timespec t;
    if (clock_gettime(clock, &t) != 0)
        return 0;
    return (uint64_t)t.tv_sec * UINT64_C(1000000000) + (uint64_t)t.tv_nsec;
}
#define clock_gettime_nsec_np ad_witness_clock_ns
#endif
