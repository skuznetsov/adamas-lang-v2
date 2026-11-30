#include "scalar_export.h"

#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>

_Static_assert(_Generic(&adamas_checked_add,
                       int32_t (*)(int32_t, int32_t): 1, default: 0),
               "expected two signed 32-bit arguments and a signed 32-bit result");

int main(int argc, char **argv) {
    if (argc == 1) {
        if ((adamas_checked_add)(19, 23) != 42 ||
            (adamas_checked_add)(-23, 19) != -4 ||
            (adamas_checked_add)(INT32_MAX, 0) != INT32_MAX) {
            return 1;
        }
        puts("scalar results ok");
        return 0;
    }

    if (argc != 2 || strcmp(argv[1], "overflow") != 0) {
        return 2;
    }
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core) != 0 ||
        puts("before overflow call") == EOF || fflush(stdout) == EOF) {
        return 2;
    }
    int32_t result = (adamas_checked_add)(INT32_MAX, 1);
    printf("returned %" PRId32 "\n", result);
    return 3;
}
