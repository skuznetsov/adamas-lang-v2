#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

int main(void) {
    alarm(15);
    for (int mode = 0; mode < 7; ++mode) {
        struct cascade_result out;
        int rc = cascade(mode, &out);
        if (rc != (mode == 2 ? CASCADE_CANCELLED : CASCADE_OK) ||
            out.value != (rc ? 0 : 42) || out.cleanup) {
            fprintf(stderr, "mode %d status %d value %d detail %d cleanup %d\n",
                    mode, rc, out.value, out.detail, out.cleanup);
            return mode + 1;
        }
    }
    return 0;
}
