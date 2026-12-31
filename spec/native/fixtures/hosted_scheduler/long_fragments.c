#include "scalar_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "long_fragments:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define PAYLOAD (257 * 4096)

static void check(int mode, int unclosed)
{
    /* Feed a regular file in fixed windows. The pipe suite separately
     * exercises short reads and all partitions of the short corpus. */
    FILE *file = tmpfile();
    CHECK(file);
    if (mode == 2) CHECK(fputc('"', file) != EOF);
    CHECK(fputc('B', file) != EOF);
    int remaining = PAYLOAD - 2;
    if (mode == 2) {
        for (int i = 0; i < 254; ++i) CHECK(fputc('A', file) != EOF);
        CHECK(fputs("\"\"\r\n", file) >= 0);
        remaining -= 257;
    }
    char bytes[4096];
    memset(bytes, 'A', sizeof(bytes));
    while (remaining) {
        int n = remaining > (int)sizeof(bytes) ? (int)sizeof(bytes) : remaining;
        CHECK(fwrite(bytes, 1, (size_t)n, file) == (size_t)n);
        remaining -= n;
    }
    CHECK(fputc('Z', file) != EOF);
    if (!unclosed) {
        if (mode == 2) CHECK(fputc('"', file) != EOF);
        CHECK(fputc(mode == 1 ? 0 : '\n', file) != EOF);
    }
    CHECK(!fflush(file) && !fseek(file, 0, SEEK_SET));
    int32_t slot = dup(fileno(file));
    CHECK(slot >= 0 && !fclose(file) && !fcntl(slot, F_SETFL, O_NONBLOCK));
    struct long_fragments_result out = {0};
    uint64_t a = heap_observed_allocations(), b = heap_observed_releases();
    int status = long_fragments(&slot, mode, &out);
    CHECK(heap_observed_allocations() == a && heap_observed_releases() == b);
    CHECK(status == LONG_FRAGMENTS_OK && slot == -1 && !out.detail && !out.cleanup);
    /* Unclosed counts the opening quote and the extra escape byte. */
    CHECK(out.value == (unclosed ? -PAYLOAD - 2 : PAYLOAD));
}

int main(void)
{
    alarm(45);
    check(0, 0);
    check(1, 0);
    check(2, 0);
    check(2, 1);
    return 0;
}
