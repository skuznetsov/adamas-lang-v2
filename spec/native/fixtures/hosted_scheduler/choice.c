#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

int main(void) {
    alarm(10);
    const int values[] = {48, 915, 25, 17, 23, 42, 33, 42, 70, -1};
    const int errors[] = {CHOICE_INVALID, CHOICE_CLOSED, CHOICE_CLOSED, CHOICE_DEADLOCK,
                          CHOICE_CANCELLED, CHOICE_INVALID, CHOICE_OVERFLOW, CHOICE_CLOSED,
                          CHOICE_LIMIT, CHOICE_LIMIT};
    for (int i = 0; i < 20; ++i) {
        struct choice_result out = {-99, -99, -99};
        int status = choice(i, &out);
        if (status != (i < 10 ? CHOICE_OK : errors[i - 10]) ||
            out.value != (i < 10 ? values[i] : 0) || out.cleanup) {
            fprintf(stderr, "mode %d status %d value %d detail %d cleanup %d\n",
                    i, status, out.value, out.detail, out.cleanup);
            return 1;
        }
    }
    return 0;
}
