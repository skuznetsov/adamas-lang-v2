#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>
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
        fprintf(stderr, "format_into:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

static int check_case(int32_t mode, int32_t runtime, const char *expected)
{
    struct format_into_case_result out = {0};
    size_t size = strlen(expected);

    if (format_into_case(mode, runtime, -1, &out) || out.value != (int32_t)size ||
        out.detail || out.cleanup) return 1;
    for (size_t i = 0; i < size; ++i) {
        if (format_into_case(mode, runtime, (int32_t)i, &out) ||
            out.value != (unsigned char)expected[i] || out.detail || out.cleanup) return 2;
    }
    return 0;
}

int main(void)
{
    alarm(10);
    heap_peak_begin();
    CHECK(check_case(0, INT32_MIN, "-2147483648") == 0);
    CHECK(check_case(0, 0, "0") == 0);
    CHECK(check_case(0, 9, "9") == 0);
    CHECK(check_case(0, -10, "-10") == 0);
    CHECK(check_case(0, 1000000000, "1000000000") == 0);
    CHECK(check_case(1, 0, "-9223372036854775808") == 0);
    CHECK(check_case(2, 0, "9223372036854775807") == 0);
    CHECK(check_case(3, 0, "255") == 0);
    CHECK(check_case(4, 0, "4294967295") == 0);
    CHECK(check_case(5, 0, "18446744073709551615") == 0);
    CHECK(check_case(6, 0, "\xce\xbb\n\t\xc3\xa9") == 0);
    heap_peak_end();
    CHECK(heap_peak_requests() == 0 && heap_peak_allocations() == 0 &&
          heap_peak_releases() == 0 && heap_peak_bytes() == 0 && heap_peak_live_bytes() == 0);
    return 0;
}
