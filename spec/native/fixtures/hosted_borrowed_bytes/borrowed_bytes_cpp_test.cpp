#include "scalar_export.h"

#include <cstdint>
#include <type_traits>

static_assert(std::is_same_v<decltype(&adamas_read_u16_be),
                             uint32_t (*)(const uint8_t *, uint64_t, uint64_t)>);

int main() {
    const uint8_t bytes[] = {0x12, 0x34};
    if (adamas_read_u16_be(bytes, 2, 0) != UINT32_C(0x1234)) {
        return 1;
    }
    if (adamas_read_u16_be(nullptr, 2, 0) != UINT32_C(65537)) {
        return 1;
    }
    return 0;
}
