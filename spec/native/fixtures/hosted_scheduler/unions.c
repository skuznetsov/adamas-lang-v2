#include "scalar_export.h"

int main(void)
{
    const int inputs[] = {-1, 0, 1, 40};
    const int expected[] = {1, 2, 3, 42};
    for (int i = 0; i < 4; ++i) {
        struct unions_result out;
        if (unions(inputs[i], &out) != UNIONS_OK || out.value != expected[i] ||
            out.detail || out.cleanup) return 1;
    }
    return 0;
}
