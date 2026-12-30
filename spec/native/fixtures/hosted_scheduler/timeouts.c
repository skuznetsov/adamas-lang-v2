#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

int main(void) {
    alarm(10);
    for (int i = 0; i < 6; ++i) {
        struct waits_result out = {0};
        int status = waits(i, &out);
        if (status != (i < 4 ? WAITS_OK : WAITS_INVALID) || out.value != (i < 4 ? 42 : 0)) {
            fprintf(stderr, "mode %d status %d value %d\n", i, status, out.value);
            return 1;
        }
    }
    return 0;
}
