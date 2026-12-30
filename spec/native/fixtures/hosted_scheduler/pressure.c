/* A real full pipe must park a writer without starving its join deadline. */
#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "pressure:%d: %s\n", __LINE__, #e); return 1; } } while (0)

int main(void)
{
    alarm(10);
    for (int full = 0; full <= 1; ++full) {
        int p[2];
        CHECK(pipe(p) == 0 && fcntl(p[1], F_SETFL, O_NONBLOCK) == 0);
        unsigned char data[512] = {0};
        size_t queued = 0;
        if (full) {
            for (size_t width = sizeof(data); width; width /= 2) {
                ssize_t n;
                while ((n = write(p[1], data, width)) > 0) queued += (size_t)n;
                CHECK(n == -1 && (errno == EAGAIN || errno == EWOULDBLOCK));
            }
            CHECK(queued > 0);
        }
        int32_t sink = p[1];
        struct pressure_result out;
        uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        CHECK(pressure(&sink, full ? 10 : 2000, &out) == PRESSURE_OK);
        CHECK(sink == -1 && !out.detail && !out.cleanup && out.value == (full ? -1 : 1));
        if (full) CHECK(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= start + 10000000);
        CHECK(fcntl(p[1], F_GETFD, 0) == -1 && errno == EBADF);
        size_t received = 0;
        ssize_t n;
        while ((n = read(p[0], data, sizeof(data))) > 0) {
            received += (size_t)n;
            for (ssize_t i = 0; i < n; ++i) CHECK(data[i] == (full ? 0 : 42));
        }
        CHECK(n == 0 && received == (full ? queued : 1) && close(p[0]) == 0);
    }
    return 0;
}
