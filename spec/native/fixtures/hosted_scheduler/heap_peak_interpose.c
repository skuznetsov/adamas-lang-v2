#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

enum { HEAP_PEAK_SLOTS = 1024 };

typedef struct {
    void *pointer;
    size_t requested;
    int active;
} heap_peak_entry;

static heap_peak_entry entries[HEAP_PEAK_SLOTS];
static atomic_flag entries_lock = ATOMIC_FLAG_INIT;
static _Atomic int measuring;
static _Atomic int overflowed;
static _Atomic uint64_t live_bytes;
static _Atomic uint64_t peak_bytes;
static _Atomic uint64_t allocations;
static _Atomic uint64_t releases;
static _Atomic uint64_t requests;
static _Atomic uint64_t fail_on_request;
/* Optional pre-free witness for tests that initialize an entire allocation.
 * The expected byte string must remain live until heap_peak_end. */
static const unsigned char *expected_bytes;
static size_t expected_size;
static _Atomic int matched_release;

static void lock_entries(void)
{
    while (atomic_flag_test_and_set_explicit(&entries_lock, memory_order_acquire)) {
    }
}

static void unlock_entries(void)
{
    atomic_flag_clear_explicit(&entries_lock, memory_order_release);
}

void heap_peak_begin(void)
{
    lock_entries();
    for (size_t i = 0; i < HEAP_PEAK_SLOTS; ++i)
        entries[i].active = 0;
    expected_bytes = NULL;
    expected_size = 0;
    atomic_store_explicit(&matched_release, 0, memory_order_relaxed);
    atomic_store_explicit(&overflowed, 0, memory_order_relaxed);
    atomic_store_explicit(&live_bytes, 0, memory_order_relaxed);
    atomic_store_explicit(&peak_bytes, 0, memory_order_relaxed);
    atomic_store_explicit(&allocations, 0, memory_order_relaxed);
    atomic_store_explicit(&releases, 0, memory_order_relaxed);
    atomic_store_explicit(&requests, 0, memory_order_relaxed);
    atomic_store_explicit(&fail_on_request, 0, memory_order_relaxed);
    atomic_store_explicit(&measuring, 1, memory_order_release);
    unlock_entries();
}

void heap_peak_expect_release(const unsigned char *bytes, size_t size)
{
    lock_entries();
    expected_bytes = bytes;
    expected_size = size;
    unlock_entries();
}

int heap_peak_matched_release(void)
{
    return atomic_load_explicit(&matched_release, memory_order_relaxed);
}

void heap_peak_end(void)
{
    atomic_store_explicit(&measuring, 0, memory_order_release);
}

uint64_t heap_peak_live_bytes(void)
{
    return atomic_load_explicit(&live_bytes, memory_order_relaxed);
}

uint64_t heap_peak_bytes(void)
{
    return atomic_load_explicit(&peak_bytes, memory_order_relaxed);
}

uint64_t heap_peak_allocations(void)
{
    return atomic_load_explicit(&allocations, memory_order_relaxed);
}

uint64_t heap_peak_releases(void)
{
    return atomic_load_explicit(&releases, memory_order_relaxed);
}

uint64_t heap_peak_requests(void)
{
    return atomic_load_explicit(&requests, memory_order_relaxed);
}

void heap_peak_fail_on_request(uint64_t request)
{
    atomic_store_explicit(&fail_on_request, request, memory_order_relaxed);
}

int heap_peak_overflowed(void)
{
    return atomic_load_explicit(&overflowed, memory_order_relaxed);
}

static void *heap_peak_malloc(size_t requested)
{
    if (atomic_load_explicit(&measuring, memory_order_acquire)) {
        uint64_t request = atomic_fetch_add_explicit(&requests, 1, memory_order_relaxed) + 1;
        if (request == atomic_load_explicit(&fail_on_request, memory_order_relaxed))
            return NULL;
    }

    void *pointer = malloc(requested);
    if (!pointer || !atomic_load_explicit(&measuring, memory_order_acquire))
        return pointer;

    lock_entries();
    if (atomic_load_explicit(&measuring, memory_order_relaxed)) {
        size_t free_slot = HEAP_PEAK_SLOTS;
        for (size_t i = 0; i < HEAP_PEAK_SLOTS; ++i) {
            if (!entries[i].active) {
                free_slot = i;
                break;
            }
        }
        if (free_slot == HEAP_PEAK_SLOTS) {
            atomic_store_explicit(&overflowed, 1, memory_order_relaxed);
        } else {
            entries[free_slot].pointer = pointer;
            entries[free_slot].requested = requested;
            entries[free_slot].active = 1;
            uint64_t live = atomic_fetch_add_explicit(&live_bytes, requested, memory_order_relaxed) + requested;
            uint64_t peak = atomic_load_explicit(&peak_bytes, memory_order_relaxed);
            if (live > peak)
                atomic_store_explicit(&peak_bytes, live, memory_order_relaxed);
            atomic_fetch_add_explicit(&allocations, 1, memory_order_relaxed);
        }
    }
    unlock_entries();
    return pointer;
}

static void heap_peak_free(void *pointer)
{
    if (pointer && atomic_load_explicit(&measuring, memory_order_acquire)) {
        lock_entries();
        if (atomic_load_explicit(&measuring, memory_order_relaxed)) {
            for (size_t i = 0; i < HEAP_PEAK_SLOTS; ++i) {
                if (entries[i].active && entries[i].pointer == pointer) {
                    if (expected_bytes && entries[i].requested == expected_size) {
                        const unsigned char *actual = pointer;
                        size_t j = 0;
                        while (j < expected_size && actual[j] == expected_bytes[j]) ++j;
                        atomic_store_explicit(&matched_release, j == expected_size, memory_order_relaxed);
                    }
                    atomic_fetch_sub_explicit(&live_bytes, entries[i].requested, memory_order_relaxed);
                    atomic_fetch_add_explicit(&releases, 1, memory_order_relaxed);
                    entries[i].active = 0;
                    break;
                }
            }
        }
        unlock_entries();
    }
    free(pointer);
}

#define INTERPOSE(replacement, original) { (const void *)(replacement), (const void *)(original) }
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement; const void *original; } heap_peak_pairs[] = {
    INTERPOSE(heap_peak_malloc, malloc),
    INTERPOSE(heap_peak_free, free),
};
