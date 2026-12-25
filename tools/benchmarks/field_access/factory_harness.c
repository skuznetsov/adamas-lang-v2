#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum {
    NODE_CLASS_ID = 0,
    HOLDER_CLASS_ID = 1,
    DEFAULT_SAMPLES = 12,
    MAX_SAMPLES = 1000,
};

typedef struct Node Node;
typedef struct Holder Holder;

struct Node {
    uint32_t class_id;
    int32_t value;
    const Node *link;
};

struct Holder {
    uint32_t class_id;
    const Node *item;
    int32_t tag;
};

_Static_assert(offsetof(Node, value) == 4 && offsetof(Node, link) == 8 &&
               sizeof(Node) == 16, "Node ABI differs from ProductCompiler layout");
_Static_assert(offsetof(Holder, item) == 8 && offsetof(Holder, tag) == 16 &&
               sizeof(Holder) == 24, "Holder ABI differs from ProductCompiler layout");

typedef Holder *(*Wrap)(Holder *, const Node *, const Node *, int32_t, Holder *, Holder *);
typedef const Node *(*Item)(const Holder *, int32_t);
typedef int32_t (*Read)(const Node *, int32_t);

typedef struct {
    Wrap wrap;
    Item item;
    Read read;
    const char *name;
} Operations;

extern Holder *adamas_wrap(Holder *, const Node *, const Node *, int32_t, Holder *, Holder *);
extern const Node *adamas_item(const Holder *, int32_t);
extern int32_t adamas_read(const Node *, int32_t);

/* These are direct Rust function pointers stored by #[used] roots. The build
 * renames the Rust keeper data symbols to these C names before linking. */
extern Wrap rust_wrap;
extern Item rust_item;
extern Read rust_read;

typedef struct {
    Node left;
    Node right;
    Holder first;
    Holder second;
} Pair;

static uint32_t random_word(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    return *state = x;
}

static int32_t choice_for(uint32_t index, size_t round) {
    switch ((index + (uint32_t)round) % 3u) {
    case 0:
        return -1;
    case 1:
        return 0;
    default:
        return 1;
    }
}

static int32_t delta_for(uint32_t index, size_t round) {
    return (int32_t)((index * 2654435761u + (uint32_t)round) % 63u) - 31;
}

static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts)) abort();
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

static int same_holder(const Holder *actual, uint32_t class_id,
                       const Node *item, int32_t tag) {
    return actual->class_id == class_id && actual->item == item && actual->tag == tag;
}

static void initialize_pair(Pair *pair, int32_t left_value, int32_t right_value) {
    pair->left.class_id = NODE_CLASS_ID;
    pair->left.value = left_value;
    pair->left.link = &pair->left;
    pair->right.class_id = NODE_CLASS_ID;
    pair->right.value = right_value;
    pair->right.link = &pair->right;
    pair->first.class_id = HOLDER_CLASS_ID;
    pair->first.item = &pair->left;
    pair->first.tag = INT32_MIN;
    pair->second.class_id = HOLDER_CLASS_ID;
    pair->second.item = &pair->right;
    pair->second.tag = INT32_MIN;
}

static int check_operations(const Operations *operations) {
    Node left = {NODE_CLASS_ID, 117, NULL};
    Node right = {NODE_CLASS_ID, -43, NULL};
    left.link = &left;
    right.link = &right;
    Holder receiver = {HOLDER_CLASS_ID, &left, 0};
    const int32_t choices[] = {-1, 0, 1, 17};

    for (size_t i = 0; i < sizeof(choices) / sizeof(*choices); ++i) {
        int32_t choice = choices[i];
        int32_t delta = (int32_t)i - 2;
        Holder first = {HOLDER_CLASS_ID, &left, INT32_MIN};
        Holder second = {HOLDER_CLASS_ID, &right, INT32_MIN};
        Holder *selected = operations->wrap(&receiver, &left, &right, choice,
                                            &first, &second);
        Holder *expected_slot = choice > 0 ? &first : &second;
        const Node *expected_node = choice > 0 ? &left : &right;
        int64_t expected_value = (int64_t)expected_node->value + delta;
        if (selected != expected_slot ||
            !same_holder(&first, HOLDER_CLASS_ID, &left, 17) ||
            !same_holder(&second, HOLDER_CLASS_ID, &right, 29) ||
            operations->item(selected, 0) != expected_node ||
            expected_value < INT32_MIN || expected_value > INT32_MAX ||
            operations->read(expected_node, delta) != (int32_t)expected_value) {
            return 0;
        }
    }
    return left.class_id == NODE_CLASS_ID && left.link == &left &&
           right.class_id == NODE_CLASS_ID && right.link == &right;
}

/* Control: the transition checker must reject a missing second-slot store. */
static Holder *wrong_wrap(Holder *receiver, const Node *left, const Node *right,
                          int32_t choice, Holder *first, Holder *second) {
    (void)receiver;
    (void)right;
    (void)choice;
    (void)second;
    *first = (Holder){HOLDER_CLASS_ID, left, 17};
    return first;
}

static int parse_samples(int argc, char **argv, size_t *samples) {
    *samples = DEFAULT_SAMPLES;
    if (argc == 1) return 1;
    if (argc != 3 || strcmp(argv[1], "--samples") != 0) return 0;
    errno = 0;
    char *end = NULL;
    unsigned long parsed = strtoul(argv[2], &end, 10);
    if (errno || !end || *end || parsed == 0 || parsed > MAX_SAMPLES) return 0;
    *samples = (size_t)parsed;
    return 1;
}

static void reset_outputs(Pair *data, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        data[i].first = (Holder){HOLDER_CLASS_ID, &data[i].left, INT32_MIN};
        data[i].second = (Holder){HOLDER_CLASS_ID, &data[i].right, INT32_MIN};
    }
}

static int validate_outputs(const Pair *data, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        const Pair *pair = &data[i];
        if (pair->left.class_id != NODE_CLASS_ID || pair->left.link != &pair->left ||
            pair->right.class_id != NODE_CLASS_ID || pair->right.link != &pair->right ||
            !same_holder(&pair->first, HOLDER_CLASS_ID, &pair->left, 17) ||
            !same_holder(&pair->second, HOLDER_CLASS_ID, &pair->right, 29)) {
            return 0;
        }
    }
    return 1;
}

static int expected_checksum(const Pair *data, const uint32_t *order,
                             size_t n, size_t rounds, uint64_t *checksum) {
    uint64_t positive = 0;
    uint64_t nonpositive = 0;
    *checksum = 0;
    for (size_t round = 0; round < rounds; ++round) {
        for (size_t i = 0; i < n; ++i) {
            uint32_t index = order[i];
            int32_t choice = choice_for(index, round);
            int32_t delta = delta_for(index, round);
            const Node *selected = choice > 0 ? &data[index].left : &data[index].right;
            int64_t result = (int64_t)selected->value + delta;
            if (result < INT32_MIN || result > INT32_MAX) return 0;
            *checksum += (uint32_t)(int32_t)result;
            if (choice > 0) ++positive;
            else ++nonpositive;
        }
    }
    return positive != 0 && nonpositive != 0;
}

/* Both implementations run this same indirect-call loop without LTO. */
__attribute__((noinline))
static uint64_t run(const Operations *operations, Holder *receiver, Pair *data,
                    const uint32_t *order, size_t n, size_t rounds, int *valid) {
    uint64_t checksum = 0;
    *valid = 1;
    for (size_t round = 0; round < rounds; ++round) {
        for (size_t i = 0; i < n; ++i) {
            uint32_t index = order[i];
            Pair *pair = &data[index];
            int32_t choice = choice_for(index, round);
            int32_t delta = delta_for(index, round);
            Holder *selected = operations->wrap(receiver, &pair->left, &pair->right,
                                                choice, &pair->first, &pair->second);
            Holder *expected_slot = choice > 0 ? &pair->first : &pair->second;
            const Node *expected_node = choice > 0 ? &pair->left : &pair->right;
            if (selected != expected_slot) {
                *valid = 0;
                return checksum;
            }
            const Node *item = operations->item(selected, 0);
            if (item != expected_node) {
                *valid = 0;
                return checksum;
            }
            int32_t result = operations->read(item, delta);
            checksum += (uint32_t)result;
        }
    }
    return checksum;
}

int main(int argc, char **argv) {
    size_t samples;
    if (!parse_samples(argc, argv, &samples)) {
        fprintf(stderr, "usage: %s [--samples 1..%d]\n", argv[0], MAX_SAMPLES);
        return 2;
    }

    const Operations adamas = {adamas_wrap, adamas_item, adamas_read, "adamas"};
    const Operations rust = {rust_wrap, rust_item, rust_read, "rust"};
    const Operations wrong = {wrong_wrap, adamas_item, adamas_read, "wrong"};
    if (check_operations(&wrong)) {
        fputs("negative control passed transition checks\n", stderr);
        return 1;
    }
    if (!check_operations(&adamas) || !check_operations(&rust)) {
        fputs("factory transition check failed\n", stderr);
        return 1;
    }

    uint32_t seed = 0x12345678u;
    for (int mode = 0; mode < 2; ++mode) {
        size_t n = mode ? (1u << 20) : 256;
        size_t rounds = mode ? 8 : 32768;
        Pair *data = malloc(n * sizeof(*data));
        uint32_t *order = malloc(n * sizeof(*order));
        if (!data || !order) {
            fputs("benchmark allocation failed\n", stderr);
            free(order);
            free(data);
            return 3;
        }
        for (size_t i = 0; i < n; ++i) {
            int32_t left = (int32_t)(random_word(&seed) % 10001u) - 5000;
            int32_t right = (int32_t)(random_word(&seed) % 10001u) - 5000;
            initialize_pair(&data[i], left, right);
            order[i] = (uint32_t)i;
        }
        if (mode) {
            for (size_t i = n - 1; i > 0; --i) {
                size_t j = random_word(&seed) % (i + 1);
                uint32_t tmp = order[i];
                order[i] = order[j];
                order[j] = tmp;
            }
        }

        Holder receiver = {HOLDER_CLASS_ID, &data[0].left, 0};
        uint64_t expected;
        if (!expected_checksum(data, order, n, rounds, &expected)) {
            fputs("invalid reference input or missing choice path\n", stderr);
            free(order);
            free(data);
            return 4;
        }
        for (int sample = -2; sample < (int)samples; ++sample) {
            for (int turn = 0; turn < 2; ++turn) {
                int which = (turn + sample + 2) & 1;
                const Operations *operations = which ? &rust : &adamas;
                reset_outputs(data, n);
                uint64_t start = now_ns();
                int valid;
                uint64_t checksum = run(operations, &receiver, data, order, n,
                                        rounds, &valid);
                uint64_t elapsed = now_ns() - start;
                if (!valid || checksum != expected || !validate_outputs(data, n)) {
                    fprintf(stderr, "%s %s transition or checksum mismatch\n",
                            mode ? "shuffled" : "hot", operations->name);
                    free(order);
                    free(data);
                    return 5;
                }
                if (sample >= 0) {
                    printf("%s,%s,%d,%" PRIu64 ",%zu,%" PRIu64 "\n",
                           mode ? "shuffled" : "hot", operations->name, sample,
                           elapsed, n * rounds, checksum);
                }
            }
        }
        free(order);
        free(data);
    }
    return 0;
}
