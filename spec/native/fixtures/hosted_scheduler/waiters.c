#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

int main(void) {
    alarm(10);
    const int expected[] = {QUEUEING_OK, QUEUEING_OK, QUEUEING_OK, QUEUEING_OK, QUEUEING_CANCELLED,
                            QUEUEING_CLOSED, QUEUEING_CLOSED, QUEUEING_OK, QUEUEING_OK};
    for (int i = 0; i < 9; ++i) {
        struct queueing_result out = {0};
        int status = queueing(i, &out);
        if (status != expected[i] || out.value != (status == QUEUEING_OK ? 13 : 0)) {
            fprintf(stderr, "mode %d status %d value %d\n", i, status, out.value);
            return 1;
        }
    }
    return 0;
}
