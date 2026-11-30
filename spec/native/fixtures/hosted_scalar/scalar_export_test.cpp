#include "scalar_export.h"

#include <stdint.h>
#include <type_traits>

static_assert(
    std::is_same_v<decltype(&adamas_checked_add), int32_t (*)(int32_t, int32_t)>,
    "expected two signed 32-bit arguments and a signed 32-bit result");

int main() {
    if (adamas_checked_add(19, 23) != 42 ||
        adamas_checked_add(-23, 19) != -4 ||
        adamas_checked_add(INT32_MAX, 0) != INT32_MAX) {
        return 1;
    }
    return 0;
}
