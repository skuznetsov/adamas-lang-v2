#include "scalar_export.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>

_Static_assert(_Generic(&adamas_read_u16_be,
                       uint32_t (*)(const uint8_t *, uint64_t, uint64_t): 1,
                       default: 0),
               "expected const byte pointer, extent, cursor, and UInt32 result");

static int check_guard_page(void) {
    const long page_size = sysconf(_SC_PAGESIZE);
    if (page_size <= 0) {
        return 2;
    }
    const size_t page = (size_t)page_size;
    uint8_t *region = mmap(NULL, page * 2, PROT_READ | PROT_WRITE,
                           MAP_PRIVATE | MAP_ANON, -1, 0);
    if (region == MAP_FAILED) {
        return 2;
    }
    uint8_t *guard = region + page;
    if (mprotect(guard, page, PROT_NONE) != 0) {
        munmap(region, page * 2);
        return 2;
    }
    region[page - 1] = 0xA5;

    puts("before guard-page call");
    fflush(stdout);
    const uint32_t result = adamas_read_u16_be(region, (uint64_t)page,
                                                (uint64_t)(page - 1));
    if (result != UINT32_C(65536)) {
        munmap(region, page * 2);
        return 1;
    }
    munmap(region, page * 2);
    puts("guard page fallback ok");
    return 0;
}

static int require_equal(const char *label, uint32_t actual, uint32_t expected) {
    if (actual == expected) {
        return 0;
    }
    fprintf(stderr, "%s: expected %u, got %u\n", label,
            (unsigned)expected, (unsigned)actual);
    return 1;
}

int main(int argc, char **argv) {
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core) != 0) {
        return 2;
    }
    if (argc == 2 && strcmp(argv[1], "--guard-page-only") == 0) {
        return check_guard_page();
    }
    if (argc != 1) {
        return 2;
    }

    _Alignas(4) const uint8_t storage[] = {0x7F, 0x12, 0x34, 0xFF, 0xFF, 0xA1, 0xB2, 0xC3};
    const uint8_t *unaligned = storage + 1;
    const uint8_t zero_pair[] = {0, 0};
    const uint32_t fallback = UINT32_C(65536);
    const uint32_t null_fallback = UINT32_C(65537);
    if (require_equal("unaligned big-endian", adamas_read_u16_be(unaligned, 4, 0),
                      UINT32_C(0x1234)) ||
        require_equal("unaligned second word", adamas_read_u16_be(unaligned, 4, 1),
                      UINT32_C(0x34FF)) ||
        require_equal("zero word", adamas_read_u16_be(zero_pair, 2, 0), 0) ||
        require_equal("65535 exact fit", adamas_read_u16_be(unaligned, 4, 2),
                      UINT32_C(65535)) ||
        require_equal("two-byte exact fit", adamas_read_u16_be(unaligned, 2, 0),
                      UINT32_C(0x1234)) ||
        require_equal("one-byte extent", adamas_read_u16_be(unaligned, 1, 0), fallback) ||
        require_equal("one byte remaining", adamas_read_u16_be(unaligned, 4, 3), fallback) ||
        require_equal("cursor at end", adamas_read_u16_be(unaligned, 4, 4), fallback) ||
        require_equal("cursor past end", adamas_read_u16_be(unaligned, 4, 5), fallback) ||
        require_equal("maximum cursor",
                      adamas_read_u16_be(unaligned, 4, UINT64_MAX), fallback) ||
        require_equal("unrepresentable cursor",
                      adamas_read_u16_be(unaligned, UINT64_MAX, UINT64_C(1) << 63), fallback) ||
        require_equal("null buffer", adamas_read_u16_be(NULL, 4, 0), null_fallback) ||
        require_equal("null buffer with maximum extent",
                      adamas_read_u16_be(NULL, UINT64_MAX, UINT64_MAX), null_fallback) ||
        require_equal("zero extent", adamas_read_u16_be(unaligned, 0, 0), fallback)) {
        return 1;
    }
    if (check_guard_page() != 0) {
        return 1;
    }
    puts("borrowed byte checks ok");
    return 0;
}
