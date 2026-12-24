#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct { uint32_t class_id; int32_t value, other; } Counter;
_Static_assert(offsetof(Counter, value) == 4 && offsetof(Counter, other) == 8 &&
               sizeof(Counter) == 12, "object layout");
typedef int32_t (*Step)(Counter *, int32_t);
extern int32_t adamas_step(Counter *, int32_t);
extern int32_t rust_step(Counter *, int32_t);

static int32_t signed_bits(uint32_t bits) {
    int32_t value;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

/* Independent reference. Reject checked overflow before calling either leaf. */
static int reference(Counter *c, int32_t delta, int32_t *result) {
    if (c->value > 0) {
        int64_t sum = (int64_t)c->value + delta;
        if (sum < INT32_MIN || sum > INT32_MAX) return 0;
        c->value = (int32_t)sum;
    } else {
        c->value = signed_bits((uint32_t)c->value - (uint32_t)delta);
    }
    *result = c->other;
    return 1;
}

static int same(Counter a, Counter b) {
    return a.class_id == b.class_id && a.value == b.value && a.other == b.other;
}

/* Check every transition, including the state change and both branch directions. */
static int check(Step leaf) {
    const struct { int32_t value, delta; } cases[] = {
        {INT32_MAX, -1}, {1, INT32_MAX - 1}, {0, INT32_MIN},
        {INT32_MIN, 1}, {-1, INT32_MAX}, {7, -8},
        {-1, -3}, {2, -1}, {1, -1}, {0, 1}
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(*cases); ++i) {
        Counter actual = {0x12345678u, cases[i].value, signed_bits(0x87654321u + (uint32_t)i)};
        Counter expected = actual;
        int32_t result;
        if (!reference(&expected, cases[i].delta, &result) ||
            leaf(&actual, cases[i].delta) != result || !same(actual, expected)) return 0;
    }
    Counter actual = {0, 7, -19}, expected = actual;
    const int32_t deltas[] = {-8, -3, 9, 2, -4, 7, -6};
    for (size_t i = 0; i < sizeof(deltas) / sizeof(*deltas); ++i) {
        int32_t result;
        if (!reference(&expected, deltas[i], &result) ||
            leaf(&actual, deltas[i]) != result || !same(actual, expected)) return 0;
    }
    return 1;
}

/* Returning the right result while omitting the store must fail. */
static int32_t wrong(Counter *c, int32_t delta) { (void)delta; return c->other; }

static uint32_t random_word(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return *state = x;
}
static int32_t delta_for(uint32_t index, size_t round) {
    return (int32_t)((index * 2654435761u + (uint32_t)round) % 63u) - 31;
}
static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts)) abort();
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

/* Both implementations use this same indirect-call loop without LTO. */
__attribute__((noinline)) static uint64_t run(Step leaf, Counter *data,
                                                const uint32_t *order, size_t n, size_t rounds) {
    uint64_t sum = 0;
    for (size_t r = 0; r < rounds; ++r)
        for (size_t i = 0; i < n; ++i) {
            uint32_t j = order[i];
            sum += (uint32_t)leaf(&data[j], delta_for(j, r));
        }
    return sum;
}

int main(void) {
    if (check(wrong) || !check(adamas_step) || !check(rust_step)) {
        fputs("step transition check failed\n", stderr);
        return 1;
    }
    uint32_t seed = 0x12345678u;
    for (int mode = 0; mode < 2; ++mode) {
        size_t n = mode ? (1u << 20) : 256, rounds = mode ? 8 : 32768;
        Counter *data = malloc(n * sizeof(*data)), *initial = malloc(n * sizeof(*initial));
        Counter *expected = malloc(n * sizeof(*expected));
        uint32_t *order = malloc(n * sizeof(*order));
        if (!data || !initial || !expected || !order) return 2;
        for (size_t i = 0; i < n; ++i) {
            initial[i] = (Counter){0, (int32_t)(random_word(&seed) % 10001u) - 5000,
                                   signed_bits(random_word(&seed))};
            order[i] = (uint32_t)i;
        }
        if (mode) for (size_t i = n - 1; i > 0; --i) {
            size_t j = random_word(&seed) % (i + 1);
            uint32_t tmp = order[i]; order[i] = order[j]; order[j] = tmp;
        }
        memcpy(expected, initial, n * sizeof(*expected));
        uint64_t checksum = 0, positive = 0, transitions = 0;
        for (size_t r = 0; r < rounds; ++r)
            for (size_t i = 0; i < n; ++i) {
                uint32_t j = order[i];
                int32_t result;
                int checked = expected[j].value > 0;
                positive += checked;
                if (!reference(&expected[j], delta_for(j, r), &result)) {
                    fputs("unsafe benchmark input\n", stderr);
                    return 3;
                }
                transitions += checked != (expected[j].value > 0);
                checksum += (uint32_t)result;
            }

        if (!positive || positive == n * rounds || !transitions) {
            fputs("missing conditional path or sign transition\n", stderr);
            return 6;
        }
        for (int sample = -2; sample < 12; ++sample)
            for (int turn = 0; turn < 2; ++turn) {
                int which = (turn + sample + 2) & 1;
                Step leaf = which ? rust_step : adamas_step;
                memcpy(data, initial, n * sizeof(*data));
                uint64_t start = now_ns();
                uint64_t sum = run(leaf, data, order, n, rounds);
                uint64_t elapsed = now_ns() - start;
                if (sum != checksum) { fputs("step checksum mismatch\n", stderr); return 4; }
                for (size_t i = 0; i < n; ++i)
                    if (!same(data[i], expected[i])) {
                        fputs("step final state mismatch\n", stderr);
                        return 5;
                    }
                if (sample >= 0) printf("%s,%s,%d,%" PRIu64 ",%zu,%" PRIu64 "\n",
                    mode ? "shuffled" : "hot", which ? "rust" : "adamas", sample,
                    elapsed, n * rounds, sum);
            }
        free(order); free(expected); free(initial); free(data);
    }
    return 0;
}
