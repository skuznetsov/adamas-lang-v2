#include <inttypes.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef struct { uint32_t class_id; int32_t value; } Counter;
_Static_assert(offsetof(Counter, value) == 4, "field offset");
_Static_assert(sizeof(Counter) == 8, "object layout");
typedef int32_t (*Leaf)(const Counter *, int32_t);
extern int32_t rust_bump(const Counter *, int32_t);
extern int32_t adamas_bump(const Counter *, int32_t);

static uint32_t random_word(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return *state = x;
}
static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts)) abort();
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
}
// One compiled call loop for both implementations; no link time optimization.
__attribute__((noinline)) static uint64_t run(Leaf leaf, const Counter *data,
                                               const uint32_t *order, size_t n, size_t rounds) {
    uint64_t sum = 0;
    for (size_t r = 0; r < rounds; ++r)
        for (size_t i = 0; i < n; ++i) {
            uint32_t j = order[i];
            int32_t delta = (int32_t)((j * 2654435761u + (uint32_t)r) & 0x7fffffffu);
            sum += (uint32_t)leaf(&data[j], delta);
        }
    return sum;
}
static int32_t wrong(const Counter *c, int32_t d) { (void)c; (void)d; return 0; }
static int check(Leaf leaf, const Counter *data, const uint32_t *order) {
    const int32_t deltas[] = {INT32_MIN, -1, 0, 1, INT32_MAX};
    for (size_t i = 0; i < 256; ++i) {
        const Counter *c = &data[order[i]];
        for (size_t k = 0; k < sizeof(deltas) / sizeof(*deltas); ++k) {
            uint32_t expected = (uint32_t)c->value + (uint32_t)deltas[k];
            if ((uint32_t)leaf(c, deltas[k]) != expected) return 0;
        }
    }
    return 1;
}
int main(void) {
    uint32_t seed = 0x12345678u;
    for (int mode = 0; mode < 2; ++mode) {
        size_t n = mode ? (1u << 20) : 256, rounds = mode ? 8 : 32768;
        Counter *data = malloc(n * sizeof(*data));
        uint32_t *order = malloc(n * sizeof(*order));
        if (!data || !order) return 2;
        for (size_t i = 0; i < n; ++i) {
            data[i].class_id = 1;
            data[i].value = (int32_t)random_word(&seed);
            order[i] = (uint32_t)i;
        }
        if (mode) for (size_t i = n - 1; i > 0; --i) {
            size_t j = random_word(&seed) % (i + 1);
            uint32_t tmp = order[i]; order[i] = order[j]; order[j] = tmp;
        }
        uint64_t expected = 0;
        for (size_t r = 0; r < rounds; ++r)
            for (size_t i = 0; i < n; ++i) {
                uint32_t j = order[i];
                expected += (uint32_t)data[j].value +
                    ((j * 2654435761u + (uint32_t)r) & 0x7fffffffu);
            }
        // Reject a deliberately incorrect leaf before accepting timings.
        if (check(wrong, data, order) || run(wrong, data, order, n, rounds) == expected) return 3;
        if (!check(adamas_bump, data, order) || !check(rust_bump, data, order)) return 5;
        for (int sample = -2; sample < 9; ++sample) {
            for (int turn = 0; turn < 2; ++turn) {
                int which = (turn + (sample + 2)) & 1;
                Leaf leaf = which ? rust_bump : adamas_bump;
                uint64_t start = now_ns();
                uint64_t sum = run(leaf, data, order, n, rounds);
                uint64_t elapsed = now_ns() - start;
                if (sum != expected) { fprintf(stderr, "checksum mismatch\n"); return 4; }
                if (sample >= 0) printf("%s,%s,%d,%" PRIu64 ",%" PRIu64 ",%" PRIu64 "\n",
                    mode ? "shuffled" : "hot", which ? "rust" : "adamas", sample, elapsed,
                    (uint64_t)(n * rounds), sum);
            }
        }
        free(order); free(data);
    }
}
