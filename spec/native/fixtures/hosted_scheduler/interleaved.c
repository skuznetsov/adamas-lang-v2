#include "scalar_export.h"
#include <unistd.h>

int main(void) {
    alarm(10);
    /* A FIFO with a wrapped head survives compaction. Its owner's new
     * descendant reuses a lower index than both of its ancestors. */
    struct interleaved_result out;
    return interleaved(&out) != INTERLEAVED_OK || out.value != 42 || out.cleanup;
}
