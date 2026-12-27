#include "scalar_export.h"
#include <stdio.h>
int main(void) {
    const int expected[] = {POOL_OK, POOL_LIMIT, POOL_DEADLOCK, POOL_CLOSED,
                            POOL_OVERFLOW, POOL_CANCELLED, POOL_INVALID, POOL_OK, POOL_OK};
    for (int i = 0; i < 9; ++i) {
        struct pool_result out;
        int status = pool(i, &out);
        if (status != expected[i] || out.value != (status ? 0 : 42) || out.cleanup) {
            fprintf(stderr, "mode %d status %d value %d\n", i, status, out.value);
            return 1;
        }
    }
    return 0;
}
