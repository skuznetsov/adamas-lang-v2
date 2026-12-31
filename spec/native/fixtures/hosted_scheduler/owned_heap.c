#define _DARWIN_C_SOURCE
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>

static _Atomic int32_t fail_size;
static _Atomic int failure_armed;
static _Atomic uint64_t live_objects;
static _Atomic uint64_t peak_objects;
static _Atomic uint64_t allocations;
static _Atomic uint64_t releases;
static _Atomic uint64_t failures;

void owned_heap_fail_request(int32_t size)
{
    atomic_store_explicit(&fail_size, size, memory_order_relaxed);
    atomic_store_explicit(&failure_armed, 1, memory_order_release);
}

void owned_heap_clear_failure(void)
{
    atomic_store_explicit(&failure_armed, 0, memory_order_release);
}

uint64_t owned_heap_live(void)
{
    return atomic_load_explicit(&live_objects, memory_order_relaxed);
}

void owned_heap_reset_peak(void)
{
    atomic_store_explicit(&peak_objects, owned_heap_live(), memory_order_relaxed);
}

uint64_t owned_heap_peak(void)
{
    return atomic_load_explicit(&peak_objects, memory_order_relaxed);
}

uint64_t owned_heap_allocations(void)
{
    return atomic_load_explicit(&allocations, memory_order_relaxed);
}

uint64_t owned_heap_releases(void)
{
    return atomic_load_explicit(&releases, memory_order_relaxed);
}

uint64_t owned_heap_failures(void)
{
    return atomic_load_explicit(&failures, memory_order_relaxed);
}

static void *owned_observe_malloc(size_t size)
{
    if (atomic_load_explicit(&failure_armed, memory_order_acquire) &&
        size == (size_t)atomic_load_explicit(&fail_size, memory_order_relaxed) &&
        atomic_exchange_explicit(&failure_armed, 0, memory_order_acq_rel)) {
        atomic_fetch_add_explicit(&failures, 1, memory_order_relaxed);
        return NULL;
    }
    void *pointer = malloc(size);
    if (pointer) {
        atomic_fetch_add_explicit(&allocations, 1, memory_order_relaxed);
        uint64_t live = atomic_fetch_add_explicit(&live_objects, 1, memory_order_relaxed) + 1;
        uint64_t peak = atomic_load_explicit(&peak_objects, memory_order_relaxed);
        while (peak < live && !atomic_compare_exchange_weak_explicit(
                   &peak_objects, &peak, live, memory_order_relaxed, memory_order_relaxed)) {}
    }
    return pointer;
}

static void owned_observe_free(void *pointer)
{
    if (pointer) {
        atomic_fetch_add_explicit(&releases, 1, memory_order_relaxed);
        atomic_fetch_sub_explicit(&live_objects, 1, memory_order_relaxed);
    }
    free(pointer);
}

#define INTERPOSE(replacement, original) { (const void *)(replacement), (const void *)(original) }
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement; const void *original; } owned_pairs[] = {
    INTERPOSE(owned_observe_malloc, malloc),
    INTERPOSE(owned_observe_free, free),
};
