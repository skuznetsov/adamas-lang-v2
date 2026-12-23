#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef EXPECTED_RESULT
#error Define EXPECTED_RESULT to the graph result
#endif

extern int adamas_elided(void);
extern int adamas_counted(void);
extern int adamas_stack(void);
extern int rust_graph(void);

typedef int (*graph_fn)(void);
static uint64_t calls;
static int64_t checksum;

int graph_sink(const char *format, ...) {
    if (!format || format[0] != '%' || format[1] != 'd' ||
        format[2] != '\n' || format[3] != '\0') {
        fputs("unexpected format\n", stderr);
        exit(1);
    }
    va_list args;
    va_start(args, format);
    int result = va_arg(args, int);
    va_end(args);
    if (result != EXPECTED_RESULT) {
        fputs("unexpected graph result\n", stderr);
        exit(1);
    }
    ++calls;
    checksum += result;
    /* printf counts decimal digits, a possible sign and the newline. */
    unsigned magnitude = result < 0 ? 0u - (unsigned)result : (unsigned)result;
    int length = result < 0 ? 2 : 1;
    while (magnitude >= 10) {
        magnitude /= 10;
        ++length;
    }
    return length + 1;
}

static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        perror("clock_gettime");
        exit(1);
    }
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

/* External visibility keeps this generic at -O2 without LTO. */
__attribute__((noinline)) uint32_t graph_run_batch(graph_fn fn, uint64_t iterations) {
    uint32_t status = 0;
    for (uint64_t i = 0; i < iterations; ++i)
        status |= (uint32_t)fn();
    return status;
}

static int wrong_graph(void) {
    graph_sink("%d\n", EXPECTED_RESULT == 0 ? 1 : 0);
    return 0;
}

int main(int argc, char **argv) {
    const uint64_t iterations = UINT64_C(250000);
    const char *names[] = {"elided", "counted", "stack", "rust"};
    graph_fn functions[] = {adamas_elided, adamas_counted, adamas_stack, rust_graph};
    /* Each implementation occupies each position and precedes each other
       implementation equally often over the four measured orders. */
    const unsigned order[4][4] = {
        {0, 1, 3, 2}, {1, 2, 0, 3},
        {2, 3, 1, 0}, {3, 0, 2, 1}
    };
    if (argc == 2 && strcmp(argv[1], "--wrong") == 0)
        return (int)graph_run_batch(wrong_graph, 1);
    if (argc != 1) return 2;

    for (int sample = -2; sample < 12; ++sample) {
        unsigned row = (unsigned)(sample + 2) % 4;
        for (unsigned turn = 0; turn < 4; ++turn) {
            unsigned implementation = order[row][turn];
            calls = 0;
            checksum = 0;
            uint64_t start = now_ns();
            uint32_t status = graph_run_batch(functions[implementation], iterations);
            uint64_t elapsed = now_ns() - start;
            if (status || calls != iterations ||
                checksum != (int64_t)iterations * (int64_t)EXPECTED_RESULT || !elapsed) {
                fputs("invalid batch\n", stderr);
                return 1;
            }
            if (sample >= 0)
                printf("%s,%d,%" PRIu64 ",%" PRIu64 ",%" PRId64 "\n",
                       names[implementation], sample, elapsed, iterations, checksum);
        }
    }
    return 0;
}
