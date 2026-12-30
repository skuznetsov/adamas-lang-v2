#include "scalar_export.h"
#include <stdio.h>

int main(void)
{
    static const int modes[] = {-2, -1, 0, 3, 11};
    static const int expected[] = {9, 7, 20, 103, 111};
    for (unsigned i = 0; i < sizeof(modes) / sizeof(modes[0]); ++i) {
        struct variants_result out = {0, 0, 0};
        int status = variants(modes[i], &out);
        if (status != VARIANTS_OK || out.value != expected[i] || out.detail || out.cleanup) {
            fprintf(stderr, "mode %d: status %d value %d detail %d cleanup %d\n",
                    modes[i], status, out.value, out.detail, out.cleanup);
            return 1;
        }
    }
    return 0;
}
