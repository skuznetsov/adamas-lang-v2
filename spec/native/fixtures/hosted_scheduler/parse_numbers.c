#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>

static int check_mode(int32_t mode, int32_t expected)
{
    struct parse_numbers_result out = {0};
    int status = parse_numbers(mode, &out);
    return status != PARSE_NUMBERS_OK || out.value != expected || out.detail || out.cleanup;
}

int main(void)
{
    static const int32_t expected[] = {
        0, INT32_MAX, INT32_MIN, 1000, 1001, 1001, 1000,
        1001, 1001, 2009, 2010, 1011, INT32_MAX, 2010,
    };
    for (int32_t mode = 0; mode < (int32_t)(sizeof(expected) / sizeof(expected[0])); ++mode) {
        if (check_mode(mode, expected[mode])) {
            fprintf(stderr, "parse_numbers: mode %d failed\n", mode);
            return 1;
        }
    }
    return 0;
}
