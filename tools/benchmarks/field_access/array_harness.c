#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { LENGTH = 256, MOST_OBJECTS = 512 };
typedef struct { uint32_t class_id; int32_t items[LENGTH], marks[LENGTH]; } Samples;
_Static_assert(offsetof(Samples, items) == 4 && offsetof(Samples, marks) == 1028 &&
               sizeof(Samples) == 2052, "object layout");
typedef int32_t (*Loop)(Samples *, int32_t);
/* Return 0 if an index would be outside an array. Count the iterations. */
typedef int (*Reference)(Samples *, int32_t, int32_t *, uint64_t *);

#define DECLARE(name) extern int32_t adamas_##name(Samples *, int32_t); \
                      extern int32_t rust_##name(Samples *, int32_t)
DECLARE(sum);
DECLARE(follow);
DECLARE(tally);
DECLARE(primes);
DECLARE(sort);

static int32_t signed_bits(uint32_t bits) {
    int32_t value;
    memcpy(&value, &bits, sizeof(value));
    return value;
}
static int inside(int32_t index) { return index >= 0 && index < LENGTH; }

/* Add from the end in 64 bits. */
static int sum_reference(Samples *s, int32_t count, int32_t *result, uint64_t *steps) {
    if (count > LENGTH) return 0;
    int64_t total = 0;
    for (int32_t i = count; i > 0; --i, ++*steps) total += s->items[i - 1];
    *result = signed_bits((uint32_t)total);
    return 1;
}

static int follow_reference(Samples *s, int32_t count, int32_t *result, uint64_t *steps) {
    *result = 0;
    for (int32_t i = 0; i < count; ++i, ++*steps) {
        if (!inside(*result)) return 0;
        *result = s->items[*result];
    }
    return 1;
}

/* Count each index separately before the array changes. */
static int tally_reference(Samples *s, int32_t count, int32_t *result, uint64_t *steps) {
    uint32_t seen[LENGTH] = {0};
    if (count > LENGTH) return 0;
    for (int32_t i = 0; i < count; ++i, ++*steps) {
        if (!inside(s->items[i])) return 0;
        ++seen[s->items[i]];
    }
    for (int32_t i = 0; i < LENGTH; ++i)
        s->marks[i] = signed_bits((uint32_t)s->marks[i] + seen[i]);
    *result = s->marks[0];
    return 1;
}

/* Test each number with divisions. The method marks multiples instead. */
static int primes_reference(Samples *s, int32_t limit, int32_t *result, uint64_t *steps) {
    if (limit > LENGTH) return 0;
    *result = 0;
    for (int32_t n = 0; n < limit; ++n) {
        int composite = 0;
        for (int32_t d = 2; d * d <= n; ++d) composite |= n % d == 0;
        s->marks[n] = composite;
        *steps += n < 2 ? 1 : 2;
        if (n < 2 || composite) continue;
        ++*result;
        *steps += (uint64_t)((limit - 1) / n - 1);
    }
    return 1;
}

static int ascending(const void *x, const void *y) {
    int32_t a = *(const int32_t *)x, b = *(const int32_t *)y;
    return (a > b) - (a < b);
}

/* The moves of an insertion sort are the pairs in the wrong order. */
static int sort_reference(Samples *s, int32_t count, int32_t *result, uint64_t *steps) {
    if (count > LENGTH) return 0;
    for (int32_t i = 1; i < count; ++i, ++*steps)
        for (int32_t j = 0; j < i; ++j) *steps += s->items[j] > s->items[i];
    if (count > 0) qsort(s->items, (size_t)count, sizeof(*s->items), ascending);
    *result = s->items[0];
    return 1;
}

static uint32_t random_word(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return *state = x;
}

enum { CYCLE, VALUES, SORTED, REVERSED, EQUAL, EXTREMES, KINDS };

static void fill(Samples *s, int kind, uint32_t *seed) {
    memset(s, 0, sizeof(*s));
    s->class_id = 0x12345678u;
    for (int32_t i = 0; i < LENGTH; ++i) {
        s->marks[i] = signed_bits(random_word(seed));
        s->items[i] = kind == VALUES ? signed_bits(random_word(seed))
                    : kind == REVERSED ? LENGTH - 1 - i
                    : kind == EQUAL ? 7
                    : kind == EXTREMES ? (i % 3 ? INT32_MIN : INT32_MAX) : i;
    }
    /* Sattolo's shuffle makes one cycle through all indices. */
    for (int32_t i = LENGTH - 1; kind == CYCLE && i > 0; --i) {
        int32_t j = (int32_t)(random_word(seed) % (uint32_t)i), swap = s->items[i];
        s->items[i] = s->items[j];
        s->items[j] = swap;
    }
}

/* Compare results and complete objects. Return the calls compared. */
static int check(Loop leaf, Reference reference) {
    const int32_t counts[] = {INT32_MIN, -1, 0, 1, 2, 3, 4, 5, 8, 31, 100, 255, 256, 257};
    uint32_t seed = 0x9abcdef1u;
    int compared = 0;
    for (int kind = 0; kind < KINDS; ++kind)
        for (size_t k = 0; k < sizeof(counts) / sizeof(*counts); ++k) {
            Samples actual, expected;
            int32_t result;
            uint64_t steps = 0;
            fill(&actual, kind, &seed);
            expected = actual;
            if (!reference(&expected, counts[k], &result, &steps)) continue;
            if (leaf(&actual, counts[k]) != result || memcmp(&actual, &expected, sizeof(actual))) return 0;
            ++compared;
        }
    return compared;
}

/* The right result without the stores must fail. */
static int32_t no_store(Samples *s, int32_t count) {
    Samples copy = *s;
    return adamas_sort(&copy, count);
}
/* One iteration too few must fail. */
static int32_t short_sum(Samples *s, int32_t count) {
    return adamas_sum(s, count > 0 ? count - 1 : count);
}

static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts)) abort();
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

typedef struct {
    const char *name;
    Loop adamas, rust;
    Reference reference;
    int kind;
    int32_t base, spread;
    size_t objects, rounds;
} Workload;

/* Vary the count so that the loop exit is not at one fixed iteration. */
static int32_t count_for(const Workload *w, size_t index, size_t round) {
    return w->base + (int32_t)((((uint32_t)index * 2654435761u + (uint32_t)round * 40503u) >> 8) % (uint32_t)w->spread);
}

/* Both implementations use this same indirect-call loop without LTO. */
__attribute__((noinline)) static uint64_t run(Loop leaf, Samples *data, const Workload *w) {
    uint64_t sum = 0;
    for (size_t r = 0; r < w->rounds; ++r)
        for (size_t i = 0; i < w->objects; ++i)
            sum += (uint32_t)leaf(&data[i], count_for(w, i, r));
    return sum;
}

int main(void) {
    /* A sorted array stays sorted, so each timed sort needs its own object. */
    const Workload workloads[] = {
        {"sum", adamas_sum, rust_sum, sum_reference, VALUES, 192, 64, 32, 4096},
        {"follow", adamas_follow, rust_follow, follow_reference, CYCLE, 192, 64, 32, 256},
        {"tally", adamas_tally, rust_tally, tally_reference, CYCLE, 192, 64, 32, 512},
        {"primes", adamas_primes, rust_primes, primes_reference, CYCLE, 192, 64, 32, 256},
        {"sort", adamas_sort, rust_sort, sort_reference, VALUES, 96, 64, MOST_OBJECTS, 1},
    };
    static Samples data[MOST_OBJECTS], initial[MOST_OBJECTS], expected[MOST_OBJECTS];
    if (check(no_store, sort_reference) || check(short_sum, sum_reference)) {
        fputs("a wrong loop passed the check\n", stderr);
        return 1;
    }
    uint32_t seed = 0x12345678u;
    for (size_t k = 0; k < sizeof(workloads) / sizeof(*workloads); ++k) {
        const Workload *w = &workloads[k];
        int compared = check(w->adamas, w->reference);
        if (compared < 40 || check(w->rust, w->reference) != compared) {
            fprintf(stderr, "%s check failed\n", w->name);
            return 1;
        }
        size_t size = w->objects * sizeof(*data);
        for (size_t i = 0; i < w->objects; ++i) fill(&initial[i], w->kind, &seed);
        memcpy(expected, initial, size);
        uint64_t checksum = 0, steps = 0;
        for (size_t r = 0; r < w->rounds; ++r)
            for (size_t i = 0; i < w->objects; ++i) {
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
                memcpy(data, initial, size);
                uint64_t start = now_ns();
                uint64_t sum = run(which ? w->rust : w->adamas, data, w);
                uint64_t elapsed = now_ns() - start;
                if (sum != checksum) { fprintf(stderr, "%s checksum mismatch\n", w->name); return 4; }
                if (memcmp(data, expected, size)) {
                    fprintf(stderr, "%s final state mismatch\n", w->name);
                    return 5;
                }
                if (sample >= 0) printf("%s,%s,%d,%" PRIu64 ",%" PRIu64 ",%" PRIu64 "\n",
                    w->name, which ? "rust" : "adamas", sample, elapsed, steps, sum);
            }
    }
    return 0;
}
