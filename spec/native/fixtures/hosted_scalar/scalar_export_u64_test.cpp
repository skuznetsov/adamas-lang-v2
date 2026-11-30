#include "scalar_export.h"

#include <cstdint>
#include <type_traits>

static_assert(
    std::is_same_v<decltype(&adamas_checked_u64),
                   uint64_t (*)(int32_t, uint64_t, uint64_t)>,
    "expected Int32, UInt64, UInt64 arguments and a UInt64 result");

static int check_results() {
    if ((adamas_checked_u64)(0, UINT64_C(0xffffffffffffffff), 4) !=
            UINT64_C(0xfffffffffffffffb) ||
        (adamas_checked_u64)(1, INT64_MAX, 1) != UINT64_C(0x8000000000000000)) {
        return 1;
    }
    return 0;
}

int main() {
    return check_results();
}
