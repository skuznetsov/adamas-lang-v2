#include "scalar_export.h"
int main(void) {
    struct words_result out;
    return words(42, &out) != WORDS_OK || out.value != 42 || out.detail || out.cleanup;
}
