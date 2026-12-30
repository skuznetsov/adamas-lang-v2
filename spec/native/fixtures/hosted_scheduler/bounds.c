#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

int main(void) {
    alarm(10);
    struct bounds_result out;
    /* The root and 63 senders fill the task table. An attempted 65th
     * cannot reuse a completed handle. Each following run starts fresh. */
    for (int i = 0; i < 128; ++i) {
        int rc = bounds(i % 2, &out);
        if (rc != (i % 2 ? BOUNDS_LIMIT : BOUNDS_OK) || out.value != (i % 2 ? 0 : 1953)) {
            fprintf(stderr, "run %d status %d value %d\n", i, rc, out.value);
            return 1;
        }
    }
    return 0;
}
