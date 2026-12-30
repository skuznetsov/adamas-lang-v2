#include "scalar_export.h"
#include <string.h>

int main(void) {
    for (int byte = 0; byte < 256; ++byte) {
        int expected = byte != 0 && strchr("0123456789ABCDEFabcdef", byte) != NULL;
        if (adamas_hex_digit(byte) != expected) return 1;
    }
    return 0;
}
