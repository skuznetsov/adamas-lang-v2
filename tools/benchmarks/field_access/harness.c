#include <inttypes.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct { uint32_t class_id; int32_t value; } Counter;
_Static_assert(offsetof(Counter, value) == 4, "field offset");
_Static_assert(sizeof(Counter) == 8, "object layout");
#ifdef FIELD_UPDATE
typedef Counter LeafCounter;
#define rust_leaf rust_update
#define adamas_leaf adamas_update
#else
typedef const Counter LeafCounter;
#define rust_leaf rust_bump
#define adamas_leaf adamas_bump
#endif
typedef int32_t (*Leaf)(LeafCounter *, int32_t);
extern int32_t rust_leaf(LeafCounter *, int32_t);
extern int32_t adamas_leaf(LeafCounter *, int32_t);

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
__attribute__((noinline)) static uint64_t run(Leaf leaf, LeafCounter *data,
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
#ifdef FIELD_UPDATE
// The right return value without its store must fail the state check.
static int32_t wrong(LeafCounter *c, int32_t d) {
    return (int32_t)((uint32_t)c->value + (uint32_t)d);
}
#else
static int32_t wrong(LeafCounter *c, int32_t d) { (void)c; (void)d; return 0; }
#endif
static int check(Leaf leaf, Counter *data, const uint32_t *order) {
    const int32_t deltas[] = {INT32_MIN, -1, 0, 1, INT32_MAX};
    for (size_t i = 0; i < 256; ++i) {
        Counter *c = &data[order[i]];
        for (size_t k = 0; k < sizeof(deltas) / sizeof(*deltas); ++k) {
#ifdef FIELD_UPDATE
            Counter original = *c;
            uint32_t expected = (uint32_t)c->value + (uint32_t)deltas[k];
            int32_t result = leaf(c, deltas[k]);
            int valid = (uint32_t)result == expected && (uint32_t)c->value == expected &&
                        c->class_id == original.class_id;
            *c = original;
            if (!valid) return 0;
#else
            uint32_t expected = (uint32_t)c->value + (uint32_t)deltas[k];
            if ((uint32_t)leaf(c, deltas[k]) != expected) return 0;
#endif
        }
    }
    return 1;
}
#ifdef FIELD_UPDATE
static int check_boundaries(Leaf leaf) {
    const int32_t starts[] = {INT32_MIN, INT32_MAX, 0, -1};
    const int32_t deltas[] = {-1, 1, INT32_MIN, INT32_MAX};
    for (size_t i = 0; i < sizeof(starts) / sizeof(*starts); ++i)
        for (size_t j = 0; j < sizeof(deltas) / sizeof(*deltas); ++j) {
            Counter c = {0x12345678u, starts[i]};
            uint32_t expected = (uint32_t)starts[i] + (uint32_t)deltas[j];
            int32_t result = leaf(&c, deltas[j]);
            if ((uint32_t)result != expected || (uint32_t)c.value != expected ||
                c.class_id != 0x12345678u) return 0;
        }
    return 1;
}
#endif
int main(void) {
    uint32_t seed = 0x12345678u;
    for (int mode = 0; mode < 2; ++mode) {
        size_t n = mode ? (1u << 20) : 256, rounds = mode ? 8 : 32768;
        Counter *data = malloc(n * sizeof(*data));
        uint32_t *order = malloc(n * sizeof(*order));
        if (!data || !order) return 2;
        for (size_t i = 0; i < n; ++i) {
            data[i].class_id = 0;
            data[i].value = (int32_t)random_word(&seed);
            order[i] = (uint32_t)i;
        }
        if (mode) for (size_t i = n - 1; i > 0; --i) {
            size_t j = random_word(&seed) % (i + 1);
            uint32_t tmp = order[i]; order[i] = order[j]; order[j] = tmp;
        }
        uint64_t expected = 0;
#ifdef FIELD_UPDATE
        Counter *initial = malloc(n * sizeof(*initial));
        uint32_t *expected_values = malloc(n * sizeof(*expected_values));
        if (!initial || !expected_values) return 2;
        memcpy(initial, data, n * sizeof(*data));
        for (size_t i = 0; i < n; ++i) expected_values[i] = (uint32_t)initial[i].value;
#endif
        for (size_t r = 0; r < rounds; ++r)
            for (size_t i = 0; i < n; ++i) {
                uint32_t j = order[i];
#ifdef FIELD_UPDATE
                expected_values[j] += (j * 2654435761u + (uint32_t)r) & 0x7fffffffu;
                expected += expected_values[j];
#else
                expected += (uint32_t)data[j].value +
                    ((j * 2654435761u + (uint32_t)r) & 0x7fffffffu);
#endif
            }
        // Reject a deliberately incorrect leaf before accepting timings.
        if (check(wrong, data, order)) return 3;
        if (run(wrong, data, order, n, rounds) == expected) return 3;
        if (!check(adamas_leaf, data, order) || !check(rust_leaf, data, order)) return 5;
#ifdef FIELD_UPDATE
        if (!check_boundaries(adamas_leaf) || !check_boundaries(rust_leaf)) return 5;
#endif
        // Exactly six measured pairs in each order.
        for (int sample = -2; sample < 12; ++sample) {
            for (int turn = 0; turn < 2; ++turn) {
                int which = (turn + (sample + 2)) & 1;
                Leaf leaf = which ? rust_leaf : adamas_leaf;
#ifdef FIELD_UPDATE
                memcpy(data, initial, n * sizeof(*data));
#endif
                uint64_t start = now_ns();
                uint64_t sum = run(leaf, data, order, n, rounds);
                uint64_t elapsed = now_ns() - start;
                if (sum != expected) { fprintf(stderr, "checksum mismatch\n"); return 4; }
#ifdef FIELD_UPDATE
                for (size_t i = 0; i < n; ++i) {
                    if ((uint32_t)data[i].value != expected_values[i] ||
                        data[i].class_id != initial[i].class_id) {
                        fprintf(stderr, "object state mismatch\n"); return 6;
                    }
                }
#endif
                if (sample >= 0) printf("%s,%s,%d,%" PRIu64 ",%" PRIu64 ",%" PRIu64 "\n",
                    mode ? "shuffled" : "hot", which ? "rust" : "adamas", sample, elapsed,
                    (uint64_t)(n * rounds), sum);
            }
        }
#ifdef FIELD_UPDATE
        free(expected_values); free(initial);
#endif
        free(order); free(data);
    }
}
