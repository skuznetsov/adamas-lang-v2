#define _DARWIN_C_SOURCE
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>

// Only the request sizes in the owner lifetime tests are observed. Keep
// the original address after free so the client can check drop order.
enum { TRACE_ALLOC = 1, TRACE_FREE = 2, TRACE_CAPACITY = 24 };

struct trace_event {
    int kind;
    uintptr_t pointer;
    size_t requested;
};

static atomic_flag trace_lock = ATOMIC_FLAG_INIT;
static struct trace_event events[TRACE_CAPACITY];
static size_t length;
static _Atomic size_t fail_request;

static void lock_trace(void)
{
    while (atomic_flag_test_and_set_explicit(&trace_lock, memory_order_acquire)) {}
}

static void unlock_trace(void)
{
    atomic_flag_clear_explicit(&trace_lock, memory_order_release);
}

static void append(int kind, void *pointer, size_t requested)
{
    // Keep extra entries so unexpected cleanup events remain visible.
    if (length < TRACE_CAPACITY)
        events[length++] = (struct trace_event){kind, (uintptr_t)pointer, requested};
}

void multi_owner_trace_reset(void)
{
    lock_trace();
    length = 0;
    fail_request = 0;
    unlock_trace();
}

void multi_owner_fail_request(size_t requested)
{
    fail_request = requested;
}

size_t multi_owner_trace_count(void)
{
    lock_trace();
    size_t count = length;
    unlock_trace();
    return count;
}

int multi_owner_trace_get(size_t index, int *kind, uintptr_t *pointer, size_t *requested)
{
    lock_trace();
    int valid = index < length;
    if (valid) {
        *kind = events[index].kind;
        *pointer = events[index].pointer;
        *requested = events[index].requested;
    }
    unlock_trace();
    return valid;
}

static void *observe_malloc(size_t requested)
{
    if (requested != 11 && requested != 17 && requested != 23 &&
        requested != 29 && requested != 31 && requested != 37 &&
        requested != 41 && requested != 43 && requested != 47)
        return malloc(requested);
    size_t expected = requested;
    void *pointer = atomic_compare_exchange_strong(&fail_request, &expected, 0) ? NULL : malloc(requested);
    lock_trace();
    append(TRACE_ALLOC, pointer, requested);
    unlock_trace();
    return pointer;
}

static void observe_free(void *pointer)
{
    if (pointer) {
        lock_trace();
        for (size_t i = length; i > 0; --i) {
            struct trace_event prior = events[i - 1];
            if (prior.pointer != (uintptr_t)pointer) continue;
            if (prior.kind == TRACE_ALLOC) append(TRACE_FREE, pointer, prior.requested);
            break;
        }
        unlock_trace();
    }
    free(pointer);
}

#define INTERPOSE(replacement, original) { (const void *)(replacement), (const void *)(original) }
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement; const void *original; } multi_owner_pairs[] = {
    INTERPOSE(observe_malloc, malloc),
    INTERPOSE(observe_free, free),
};
