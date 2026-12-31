#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

/* A missing terminator must not lead to a read beyond the borrowed view.
 * The source page is read-only while the generated code runs. */
static int at_end(uint8_t *end, size_t page, const char *text, size_t n, int kind, int expected)
{
    struct number_result r;
    if (n > page || mprotect(end - page, page, PROT_READ | PROT_WRITE)) return 1;
    memcpy(end - n, text, n);
    if (mprotect(end - page, page, PROT_READ)) return 1;
    return number(end - n, n, 0, (int32_t)n, kind, &r) || r.value != expected || r.detail || r.cleanup;
}

int main(void)
{
    struct number_result r;
    size_t page = (size_t)sysconf(_SC_PAGESIZE);
    uint8_t *p = mmap(NULL, 2 * page, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) return 1;
    uint8_t *end = p + page;
#define TOKEN(s, kind, expected) \
    do { if (at_end(end, page, s, sizeof(s) - 1, kind, expected)) return __LINE__; } while (0)
    TOKEN("-2147483648", 0, INT32_MIN);
    TOKEN("+2147483647", 0, INT32_MAX);
    TOKEN("-2147483649", 0, 210);
    TOKEN("2147483648x", 0, 110);
    TOKEN("1\0002", 0, 101);
    TOKEN("0xff", 0, 101);
    TOKEN("1_0", 0, 101);
    TOKEN("-", 1, 101);
    TOKEN("-0.00e99999999999999", 1, 0);
    TOKEN("1.00000000000000011102230246251565404236316680908203125", 1, 1);
    TOKEN("1.00000000000000033306690738754696212708950042724609375", 1, 5);
    TOKEN("2.4703282292062327e-324", 1, 323);
    TOKEN("2.4703282292062328e-324", 1, 3);
    TOKEN("1.7976931348623157e308", 1, 4);
    TOKEN("1.7976931348623158e308", 1, 4);
    TOKEN("1.7976931348623159e308", 1, 222);
    TOKEN("1e999999999999999x", 1, 117);
    TOKEN("1e-", 1, 103);
    TOKEN("1.2\0003", 1, 103);
    TOKEN("NaN", 1, 100);
    TOKEN("-Inf", 1, 101);
    TOKEN("1\xc2\xa0", 1, 101);

    char long_number[2100];
    const char tie[] = "1.00000000000000011102230246251565404236316680908203125";
    memset(long_number, '0', sizeof(long_number));
    memcpy(long_number, tie, sizeof(tie) - 1);
    if (at_end(end, page, long_number, sizeof(long_number), 1, 1)) return 2;
    long_number[sizeof(long_number) - 1] = '1';
    if (at_end(end, page, long_number, sizeof(long_number), 1, 2)) return 3;
    memset(long_number, '0', sizeof(long_number));
    long_number[0] = '1';
    memcpy(long_number + 2094, "e-2093", 6);
    if (at_end(end, page, long_number, sizeof(long_number), 1, 1)) return 4;
    /* Exactly 2^-1075 = 5^1075 / 10^1075. Form its decimal expansion
     * without asking the host float parser to classify its own ties. */
    memset(long_number, '0', sizeof(long_number));
    long_number[1] = '.';
    long_number[1076] = '1';
    for (int step = 0; step < 1075; ++step) {
        int carry = 0;
        for (int i = 1076; i >= 2; --i) {
            int v = 5 * (long_number[i] - '0') + carry;
            long_number[i] = '0' + v % 10;
            carry = v / 10;
        }
    }
    if (at_end(end, page, long_number, sizeof(long_number), 1, 300 + sizeof(long_number))) return 13;
    long_number[sizeof(long_number) - 1] = '1';
    if (at_end(end, page, long_number, sizeof(long_number), 1, 3)) return 14;
    if (munmap(p, 2 * page)) return 5;

    const uint8_t data[] = {'x', '4', '2', '!', '7'};
    if (number(data, 5, 1, 2, 0, &r) || r.value != 42) return 6;
    if (number(data, 5, 1, 3, 0, &r) || r.value != 102) return 7;
    if (number(data, 5, 1, 3, 1, &r) || r.value != 102) return 8;
    if (number(data, 5, 2, 4, 1, &r) != NUMBER_INVALID || r.detail != 4) return 9;
    if (number(NULL, 0, 0, 0, 1, &r) || r.value != 100) return 10;
    if (number(NULL, 0, 0, 0, 0, &r) || r.value != 100) return 11;
    if (number(NULL, 1, 0, 1, 0, &r) != NUMBER_INVALID_ARGUMENT) return 12;
    return 0;
}
