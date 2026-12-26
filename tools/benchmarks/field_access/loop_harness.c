#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct { uint32_t class_id; int32_t a, b; } Pair;
_Static_assert(offsetof(Pair, a) == 4 && offsetof(Pair, b) == 8 &&
               sizeof(Pair) == 12, "object layout");
typedef int32_t (*Loop)(Pair *, int32_t);
/* Return 0 if a checked addition would overflow. Count the iterations. */
typedef int (*Reference)(Pair *, int32_t, int32_t *, uint64_t *);

#define DECLARE(name) extern int32_t adamas_##name(Pair *, int32_t); \
                      extern int32_t rust_##name(Pair *, int32_t)
DECLARE(fibonacci);
DECLARE(gcd);
DECLARE(rows);
DECLARE(walk);

static int32_t signed_bits(uint32_t bits) {
    int32_t value;
    memcpy(&value, &bits, sizeof(value));
    return value;
}
static int32_t wrap(int64_t value) { return signed_bits((uint32_t)value); }
static int fits(int64_t value) { return value >= INT32_MIN && value <= INT32_MAX; }

static int fibonacci_reference(Pair *p, int32_t count, int32_t *result, uint64_t *steps) {
    for (int64_t i = 0; i < count; ++i, ++*steps) {
        int32_t next = wrap((int64_t)p->a + p->b);
        p->a = p->b;
        p->b = next;
    }
    *result = p->a;
    return 1;
}

/* The method subtracts. Euclid's division gives the result independently.
   Subtraction can take billions of rounds, so refuse such inputs. */
static int gcd_reference(Pair *p, int32_t unused, int32_t *result, uint64_t *steps) {
    (void)unused;
    if (p->b <= 0) { *result = p->a; return 1; }
    if (p->a <= 0) return 0;
    int32_t high = p->a, low = p->b;
    uint64_t rounds = 0;
    while (low > 0) {
        if (rounds > 200000) return 0;
        if (high > low) {
            int32_t times = (high - 1) / low;
            high -= times * low;
            rounds += (uint64_t)times;
        } else {
            int32_t old = high;
            high = low;
            low -= old;
            ++rounds;
        }
    }
    int32_t x = p->a, y = p->b;
    while (y) { int32_t t = x % y; x = y; y = t; }
    *steps += rounds;
    *result = x;
    return x == high;
}

static int rows_reference(Pair *p, int32_t count, int32_t *result, uint64_t *steps) {
    int64_t cells = count > 0 ? (int64_t)count * ((int64_t)count + 1) / 2 : 0;
    if (cells > INT32_MAX) return 0;
    int64_t total = cells * p->a;
    if (!fits(total) || !fits(total + p->b)) return 0;
    *steps += (uint64_t)cells;
    *result = (int32_t)(total + p->b);
    return 1;
}

static int walk_reference(Pair *p, int32_t limit, int32_t *result, uint64_t *steps) {
    if (limit > INT32_MAX - 2) return 0;
    int32_t position = limit > 0 ? limit : 0;
    for (int32_t i = 0; i < position; ++i) {
        if (i < 2) p->a = wrap((int64_t)p->a - 1);
        if (i > 7) p->a = wrap((int64_t)p->a + 3);
        if (i > 3 && i < 8) p->b = i;
        if (!fits((int64_t)p->b + i)) return 0;
    }
    if (!fits((int64_t)p->a + p->b)) return 0;
    *steps += (uint64_t)position;
    *result = wrap((int64_t)p->a + p->b + position);
    return 1;
}

static int same(Pair x, Pair y) {
    return x.class_id == y.class_id && x.a == y.a && x.b == y.b;
}

/* Check short and empty loops with many fields. Return the calls compared. */
static int check(Loop leaf, Reference reference) {
    const int32_t values[] = {0, 1, 2, 3, 7, 12, 1071, 462, -1, -5, 100000,
                              INT32_MAX, INT32_MIN, INT32_MAX - 40};
    const int32_t counts[] = {INT32_MIN, -1, 0, 1, 2, 3, 4, 5, 8, 9, 10, 47};
    const size_t n = sizeof(values) / sizeof(*values), m = sizeof(counts) / sizeof(*counts);
    int compared = 0;
    for (size_t i = 0; i < n; ++i)
        for (size_t j = 0; j < n; ++j)
            for (size_t k = 0; k < m; ++k) {
                Pair actual = {0x12345678u, values[i], values[j]}, expected = actual;
                int32_t result;
                uint64_t steps = 0;
                if (!reference(&expected, counts[k], &result, &steps)) continue;
                if (leaf(&actual, counts[k]) != result || !same(actual, expected)) return 0;
                ++compared;
            }
    return compared;
}

/* The right result without the stores must fail. */
static int32_t no_store(Pair *p, int32_t count) {
    Pair copy = *p;
    return adamas_fibonacci(&copy, count);
}
/* One iteration too few must fail. */
static int32_t short_rows(Pair *p, int32_t count) {
    return adamas_rows(p, count > 0 ? count - 1 : count);
}

static uint32_t random_word(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return *state = x;
}
static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts)) abort();
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

enum { OBJECTS = 256 };
typedef struct { const char *name; Loop adamas, rust; Reference reference; int32_t base, spread; size_t rounds; } Workload;

/* Vary the count so that the loop exit is not at one fixed iteration. */
static int32_t count_for(const Workload *w, size_t index, size_t round) {
    return w->base + (int32_t)((((uint32_t)index * 2654435761u + (uint32_t)round * 40503u) >> 8) % (uint32_t)w->spread);
}

/* Both implementations use this same indirect-call loop without LTO. */
__attribute__((noinline)) static uint64_t run(Loop leaf, Pair *data, const Workload *w) {
    uint64_t sum = 0;
    for (size_t r = 0; r < w->rounds; ++r)
        for (size_t i = 0; i < OBJECTS; ++i)
            sum += (uint32_t)leaf(&data[i], count_for(w, i, r));
    return sum;
}

int main(void) {
    const Workload workloads[] = {
        {"fibonacci", adamas_fibonacci, rust_fibonacci, fibonacci_reference, 400, 200, 256},
        {"gcd", adamas_gcd, rust_gcd, gcd_reference, 0, 1, 512},
        {"rows", adamas_rows, rust_rows, rows_reference, 20, 24, 128},
        {"walk", adamas_walk, rust_walk, walk_reference, 400, 200, 256},
    };
    if (check(no_store, fibonacci_reference) || check(short_rows, rows_reference)) {
        fputs("a wrong loop passed the check\n", stderr);
        return 1;
    }
    uint32_t seed = 0x12345678u;
    for (size_t k = 0; k < sizeof(workloads) / sizeof(*workloads); ++k) {
        const Workload *w = &workloads[k];
        int compared = check(w->adamas, w->reference);
        if (compared < 100 || check(w->rust, w->reference) != compared) {
            fprintf(stderr, "%s check failed\n", w->name);
            return 1;
        }
        Pair data[OBJECTS], initial[OBJECTS], expected[OBJECTS];
        for (size_t i = 0; i < OBJECTS; ++i)
            initial[i] = (Pair){0, (int32_t)(random_word(&seed) % 5000u) + 1,
                                (int32_t)(random_word(&seed) % 5000u) + 1};
        memcpy(expected, initial, sizeof(expected));
        uint64_t checksum = 0, steps = 0;
        for (size_t r = 0; r < w->rounds; ++r)
            for (size_t i = 0; i < OBJECTS; ++i) {
                int32_t result;
                if (!w->reference(&expected[i], count_for(w, i, r), &result, &steps)) {
                    fputs("unsafe benchmark input\n", stderr);
                    return 3;
                }
                checksum += (uint32_t)result;
            }
        for (int sample = -2; sample < 12; ++sample)
            for (int turn = 0; turn < 2; ++turn) {
                int which = (turn + sample + 2) & 1;
                memcpy(data, initial, sizeof(data));
                uint64_t start = now_ns();
                uint64_t sum = run(which ? w->rust : w->adamas, data, w);
                uint64_t elapsed = now_ns() - start;
                if (sum != checksum) { fprintf(stderr, "%s checksum mismatch\n", w->name); return 4; }
                for (size_t i = 0; i < OBJECTS; ++i)
                    if (!same(data[i], expected[i])) {
                        fprintf(stderr, "%s final state mismatch\n", w->name);
                        return 5;
                    }
                if (sample >= 0) printf("%s,%s,%d,%" PRIu64 ",%" PRIu64 ",%" PRIu64 "\n",
                    w->name, which ? "rust" : "adamas", sample, elapsed, steps, sum);
            }
    }
    return 0;
}
