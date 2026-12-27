#include "scalar_export.h"

#include <stdint.h>
#include <stdio.h>

#ifdef __cplusplus
#include <type_traits>
static_assert(std::is_same_v<decltype(&exported), int32_t (*)(int32_t *, int32_t)>);
#else
_Static_assert(_Generic(&exported, int32_t (*)(int32_t *, int32_t): 1, default: 0),
               "expected a borrowed Int32 pointer, mode and Int32 result");
#endif

/* Scenarios, read faults, and close faults are independent controls. */
#define MODE(scenario, read_fault, close_fault) ((scenario) * 100 + (read_fault) * 10 + (close_fault))

static int check(int32_t mode, int32_t result, int32_t trace)
{
    struct { int32_t before, slot, after; } state = {111, 77, 222};
    const int32_t actual = exported(&state.slot, mode);
    if (actual == result && state.slot == trace && state.before == 111 && state.after == 222) {
        return 0;
    }
    fprintf(stderr, "mode %d: result %d, trace %d, guards %d/%d\n",
            (int)mode, (int)actual, (int)state.slot, (int)state.before, (int)state.after);
    return 1;
}

int main(void)
{
    return check(MODE(5, 0, 0), -101, 1) ||     /* acquisition failed */
           check(MODE(5, 0, 1), -101, 1) ||    /* no close after failed open */
           check(MODE(6, 0, 0), 42, 1234) ||    /* break closes before resuming */
           check(MODE(6, 0, 1), -303, 1234) ||  /* break, close failed */
           check(MODE(0, 0, 0), 42, 1234) ||   /* exhaustion */
           check(MODE(0, 1, 0), -202, 1234) || /* read failed */
           check(MODE(0, 0, 1), -303, 1234) || /* close failed at exhaustion */
           check(MODE(0, 1, 1), -202, 1234) || /* read and close failed */
           check(MODE(0, 2, 0), -205, 1234) || /* short read */
           check(MODE(0, 2, 1), -205, 1234) || /* short read and close failed */
           check(MODE(1, 0, 0), 42, 124) ||    /* early return */
           check(MODE(1, 0, 1), -303, 124) ||  /* early return, close failed */
           check(MODE(2, 0, 0), 42, 124) ||    /* repeated successful close and pull */
           check(MODE(2, 0, 1), -303, 124) ||  /* repeated failed close and pull */
           check(MODE(3, 0, 0), -404, 124) ||  /* processing failed before close */
           check(MODE(3, 0, 1), -404, 124) ||  /* processing and automatic close failed */
           check(MODE(4, 0, 0), -404, 124) ||  /* processing failed after close */
           check(MODE(4, 0, 1), -404, 124);    /* processing and explicit close failed */
}
