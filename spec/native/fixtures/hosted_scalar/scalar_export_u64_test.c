#include "scalar_export.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>

_Static_assert(_Generic(&adamas_checked_u64,
                        uint64_t (*)(int32_t, uint64_t, uint64_t): 1,
                        default: 0),
               "expected Int32, UInt64, UInt64 arguments and a UInt64 result");

static int check_results(void) {
    if ((adamas_checked_u64)(0, 4, 4) != UINT64_C(0) ||
        (adamas_checked_u64)(0, UINT64_MAX, 4) != UINT64_MAX - UINT64_C(4) ||
        (adamas_checked_u64)(0, UINT64_MAX, 0) != UINT64_MAX ||
        (adamas_checked_u64)(0, UINT64_C(0x8000000000000000), 1) !=
            UINT64_C(0x7fffffffffffffff)) {
        return 1;
    }

    if ((adamas_checked_u64)(1, (uint64_t)INT64_MAX, 1) !=
            UINT64_C(0x8000000000000000) ||
        (adamas_checked_u64)(1, UINT64_MAX, 0) != UINT64_MAX) {
        return 2;
    }

    if ((adamas_checked_u64)(2, 4, 1) != UINT64_C(2) ||
        (adamas_checked_u64)(2, 4, 3) != UINT64_C(0x8000000000000002) ||
        (adamas_checked_u64)(2, 4, 4) != UINT64_C(0x8000000000000002) ||
        (adamas_checked_u64)(2, 4, UINT64_MAX) != UINT64_C(0x8000000000000002) ||
        (adamas_checked_u64)(2, UINT64_MAX, 4) != UINT64_C(2)) {
        return 3;
    }

    if ((adamas_checked_u64)(3, 4, 4) != UINT64_C(0x8000000000000003) ||
        (adamas_checked_u64)(3, UINT64_MAX, 4) != UINT64_C(0x8000000000000003)) {
        return 4;
    }

    if ((adamas_checked_u64)(4, UINT64_MAX, 0) != UINT64_C(0x8000000000000004) ||
        (adamas_checked_u64)(4, 8, 4) != UINT64_C(0x8000000000000004) ||
        (adamas_checked_u64)(4, 4, 1) != UINT64_C(4) ||
        (adamas_checked_u64)(4, UINT64_MAX, UINT64_MAX - UINT64_C(3)) != UINT64_C(4)) {
        return 5;
    }
    return 0;
}

static int prepare_trap(void) {
    const struct rlimit no_core = {0, 0};
    return setrlimit(RLIMIT_CORE, &no_core) != 0;
}

int main(int argc, char **argv) {
    if (argc == 1) {
        int result = check_results();
        if (result != 0) {
            return result;
        }
        puts("UInt64 C scalar results ok");
        return 0;
    }

    if (argc != 2 || prepare_trap() != 0) {
        return 2;
    }
    if (strcmp(argv[1], "add-overflow") == 0) {
        if (puts("before UInt64 addition overflow") == EOF || fflush(stdout) == EOF) {
            return 2;
        }
        (void)(adamas_checked_u64)(1, UINT64_MAX, 1);
        return 3;
    }
    if (strcmp(argv[1], "sub-underflow") == 0) {
        if (puts("before UInt64 subtraction underflow") == EOF || fflush(stdout) == EOF) {
            return 2;
        }
        (void)(adamas_checked_u64)(0, 3, 4);
        return 3;
    }
    if (strcmp(argv[1], "inverted-guard-underflow") == 0) {
        if (puts("before inverted UInt64 guard underflow") == EOF || fflush(stdout) == EOF) {
            return 2;
        }
        (void)(adamas_checked_u64)(3, 4, UINT64_MAX);
        return 3;
    }
    return 2;
}
