#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>

static int check_mode(int32_t mode, int32_t expected)
{
    struct parse_roundtrip_result out = {0};
    int status = parse_roundtrip(mode, &out);
    return status != PARSE_ROUNDTRIP_OK || out.value != expected || out.detail || out.cleanup;
}

int main(void)
{
    static const int32_t expected[] = {
        200, 201, 202, 203, 204, 1000, 1001, 1000,
        1002, 1002, 1003, 1000, 1001, 2005, 3006, 1005,
        216, 217, 218, 219, 2005, 221,
    };
    for (int32_t mode = 0; mode < (int32_t)(sizeof(expected) / sizeof(expected[0])); ++mode) {
        if (check_mode(mode, expected[mode])) {
            fprintf(stderr, "parse_roundtrip: mode %d failed\n", mode);
            return 1;
        }
    }
    return 0;
}
