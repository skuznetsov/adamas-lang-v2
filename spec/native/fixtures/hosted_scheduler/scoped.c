#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

int main(void) {
    const int expected[] = {SCOPED_OK, SCOPED_DEADLOCK, SCOPED_INVALID, SCOPED_INVALID,
                            SCOPED_CANCELLED, SCOPED_LIMIT, SCOPED_OK, SCOPED_OK, SCOPED_OK, SCOPED_OK};
    alarm(15);
    for (int mode = 0; mode < 10; ++mode) {
        struct scoped_result out;
        int rc = scoped(mode, &out);
        if (rc != expected[mode] || out.value != (rc ? 0 : 42) || out.cleanup) {
            fprintf(stderr, "mode %d status %d value %d detail %d cleanup %d\n",
                    mode, rc, out.value, out.detail, out.cleanup);
            return mode + 1;
        }
    }
    return 0;
}
