#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern void heap_peak_begin(void);
extern void heap_peak_end(void);
extern uint64_t heap_peak_live_bytes(void);
extern uint64_t heap_peak_bytes(void);
extern uint64_t heap_peak_allocations(void);
extern uint64_t heap_peak_releases(void);
extern uint64_t heap_peak_requests(void);
extern void heap_peak_fail_on_request(uint64_t request);
extern int heap_peak_overflowed(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "heap_peak:%d: %s\n", __LINE__, #test); \
        return 1; \
    } \
} while (0)

int main(int argc, char **argv)
{
    struct heap_peak_result out = {0};
    int fail_second = argc == 2 && strcmp(argv[1], "fail-second") == 0;
    CHECK(argc == 1 || fail_second);
    alarm(12);
    heap_peak_begin();
    if (fail_second)
        heap_peak_fail_on_request(2);
    int status = heap_peak(&out);
    heap_peak_end();

    uint64_t peak = heap_peak_bytes();
    uint64_t allocations = heap_peak_allocations();
    uint64_t releases = heap_peak_releases();
    uint64_t live = heap_peak_live_bytes();
    CHECK(status == HEAP_PEAK_OK && !out.detail && !out.cleanup);
    CHECK(!heap_peak_overflowed());
    printf("%d %d %llu %llu %llu %llu %llu\n", status, out.value, (unsigned long long)peak,
           (unsigned long long)allocations, (unsigned long long)releases,
           (unsigned long long)live, (unsigned long long)heap_peak_requests());
    return 0;
}
