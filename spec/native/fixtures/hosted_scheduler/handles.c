#include "scalar_export.h"

int main(void)
{
    const int expected[] = {HANDLES_OK, HANDLES_INVALID, HANDLES_CANCELLED, HANDLES_OK};
    for (int i = 0; i < 4; ++i) {
        struct handles_result out;
        if (handles(i, &out) != expected[i] || out.value != (expected[i] ? 0 : 42) ||
            out.cleanup) return i + 1;
    }
    return 0;
}
