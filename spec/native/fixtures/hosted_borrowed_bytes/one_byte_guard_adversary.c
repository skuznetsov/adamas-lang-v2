#include <stdint.h>

uint32_t adamas_read_u16_be(const uint8_t *bytes, uint64_t extent, uint64_t cursor) {
    if (bytes == 0 || cursor >= extent) {
        return UINT32_C(65537);
    }
    const uint32_t high = *(const volatile uint8_t *)(bytes + cursor);
    const uint32_t low = *(const volatile uint8_t *)(bytes + cursor + 1);
    return (high << 8) | low;
}
