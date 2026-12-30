#include "scalar_export.h"
#include <stdio.h>

int main(void) {
    const int capacities[] = { 0, 1, 2, 64, 65, 0 };
    for (unsigned i = 0; i < sizeof capacities / sizeof capacities[0]; i++) {
        struct messages_result out = {0, 0, 0};
        int n = capacities[i];
        int status = messages(n, &out);
        if (status != (n == 65 ? MESSAGES_LIMIT : MESSAGES_OK) ||
            out.value != (n == 65 ? 0 : 131135) || out.cleanup) {
            fprintf(stderr, "capacity=%d status=%d value=%d\n", n, status, out.value);
            return 1;
        }
    }
    return 0;
}
