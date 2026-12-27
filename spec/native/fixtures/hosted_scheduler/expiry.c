#include "scalar_export.h"
#include <unistd.h>
int main(void) {
    alarm(10);
    for (int mode = 0; mode < 4; ++mode) {
        struct expiry_result out;
        if (expiry(mode, &out) != EXPIRY_OK || out.value != 42 || out.detail || out.cleanup)
            return mode + 1;
    }
    return 0;
}
