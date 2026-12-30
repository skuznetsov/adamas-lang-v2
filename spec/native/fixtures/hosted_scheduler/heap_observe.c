/*
 * Link this Darwin interposer as a dylib into the witness executable.
 * Count API attempts, including failed allocations and reallocations. The
 * original functions retain their normal allocation and ownership behavior.
 * Calls through private allocator entry points and direct VM allocation are
 * outside this observation. The caller must also inspect the generated
 * object's imports when extending the runtime's external interface.
 */
#define _DARWIN_C_SOURCE
#include <malloc/malloc.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>

static _Atomic uint64_t allocations, releases;

uint64_t heap_observed_allocations(void)
{
    return atomic_load_explicit(&allocations, memory_order_relaxed);
}

uint64_t heap_observed_releases(void)
{
    return atomic_load_explicit(&releases, memory_order_relaxed);
}

static void count_allocation(void)
{
    atomic_fetch_add_explicit(&allocations, 1, memory_order_relaxed);
}

static void count_release(void)
{
    atomic_fetch_add_explicit(&releases, 1, memory_order_relaxed);
}

static void *observe_malloc(size_t n)
{
    count_allocation();
    return malloc(n);
}

static void *observe_calloc(size_t n, size_t size)
{
    count_allocation();
    return calloc(n, size);
}

static void *observe_realloc(void *p, size_t n)
{
    count_allocation();
    return realloc(p, n);
}

static void observe_free(void *p)
{
    count_release();
    free(p);
}

static int observe_posix_memalign(void **p, size_t alignment, size_t size)
{
    count_allocation();
    return posix_memalign(p, alignment, size);
}

static void *observe_aligned_alloc(size_t alignment, size_t size)
{
    count_allocation();
    return aligned_alloc(alignment, size);
}

static void *observe_valloc(size_t size)
{
    count_allocation();
    return valloc(size);
}

static void *observe_zone_malloc(malloc_zone_t *zone, size_t size)
{
    count_allocation();
    return malloc_zone_malloc(zone, size);
}

static void *observe_zone_calloc(malloc_zone_t *zone, size_t n, size_t size)
{
    count_allocation();
    return malloc_zone_calloc(zone, n, size);
}

static void *observe_zone_realloc(malloc_zone_t *zone, void *p, size_t size)
{
    count_allocation();
    return malloc_zone_realloc(zone, p, size);
}

static void *observe_zone_valloc(malloc_zone_t *zone, size_t size)
{
    count_allocation();
    return malloc_zone_valloc(zone, size);
}

static void *observe_zone_memalign(malloc_zone_t *zone, size_t alignment, size_t size)
{
    count_allocation();
    return malloc_zone_memalign(zone, alignment, size);
}

static void *observe_zone_options(malloc_zone_t *zone, size_t alignment, size_t size,
                                  malloc_zone_malloc_options_t options)
{
    count_allocation();
    return malloc_zone_malloc_with_options(zone, alignment, size, options);
}

static void observe_zone_free(malloc_zone_t *zone, void *p)
{
    count_release();
    malloc_zone_free(zone, p);
}

/* Darwin's typed allocation entry points can be emitted by the compiler. */
static void *observe_type_malloc(size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_malloc(size, type);
}

static void *observe_type_calloc(size_t n, size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_calloc(n, size, type);
}

static void *observe_type_realloc(void *p, size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_realloc(p, size, type);
}

static void observe_type_free(void *p, malloc_type_id_t type)
{
    count_release();
    malloc_type_free(p, type);
}

static void *observe_type_valloc(size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_valloc(size, type);
}

static void *observe_type_aligned_alloc(size_t alignment, size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_aligned_alloc(alignment, size, type);
}

static int observe_type_posix_memalign(void **p, size_t alignment, size_t size,
                                       malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_posix_memalign(p, alignment, size, type);
}

static void *observe_type_zone_malloc(malloc_zone_t *zone, size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_zone_malloc(zone, size, type);
}

static void *observe_type_zone_calloc(malloc_zone_t *zone, size_t n, size_t size,
                                      malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_zone_calloc(zone, n, size, type);
}

static void *observe_type_zone_realloc(malloc_zone_t *zone, void *p, size_t size,
                                       malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_zone_realloc(zone, p, size, type);
}

static void observe_type_zone_free(malloc_zone_t *zone, void *p, malloc_type_id_t type)
{
    count_release();
    malloc_type_zone_free(zone, p, type);
}

static void *observe_type_zone_valloc(malloc_zone_t *zone, size_t size, malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_zone_valloc(zone, size, type);
}

static void *observe_type_zone_memalign(malloc_zone_t *zone, size_t alignment, size_t size,
                                         malloc_type_id_t type)
{
    count_allocation();
    return malloc_type_zone_memalign(zone, alignment, size, type);
}

static void *observe_type_zone_options(malloc_zone_t *zone, size_t alignment, size_t size,
                                       malloc_type_id_t type, malloc_zone_malloc_options_t options)
{
    count_allocation();
    return malloc_type_zone_malloc_with_options(zone, alignment, size, type, options);
}

/* dyld binds each replacement's call to the original implementation.
 * Linking this dylib as a normal dependency scopes it to this test process.
 */
#define INTERPOSE(replacement, original) { (const void *)(replacement), (const void *)(original) }
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement; const void *original; } pairs[] = {
    INTERPOSE(observe_malloc, malloc),
    INTERPOSE(observe_calloc, calloc),
    INTERPOSE(observe_realloc, realloc),
    INTERPOSE(observe_free, free),
    INTERPOSE(observe_posix_memalign, posix_memalign),
    INTERPOSE(observe_aligned_alloc, aligned_alloc),
    INTERPOSE(observe_valloc, valloc),
    INTERPOSE(observe_zone_malloc, malloc_zone_malloc),
    INTERPOSE(observe_zone_calloc, malloc_zone_calloc),
    INTERPOSE(observe_zone_realloc, malloc_zone_realloc),
    INTERPOSE(observe_zone_valloc, malloc_zone_valloc),
    INTERPOSE(observe_zone_memalign, malloc_zone_memalign),
    INTERPOSE(observe_zone_options, malloc_zone_malloc_with_options),
    INTERPOSE(observe_zone_free, malloc_zone_free),
    INTERPOSE(observe_type_malloc, malloc_type_malloc),
    INTERPOSE(observe_type_calloc, malloc_type_calloc),
    INTERPOSE(observe_type_realloc, malloc_type_realloc),
    INTERPOSE(observe_type_free, malloc_type_free),
    INTERPOSE(observe_type_valloc, malloc_type_valloc),
    INTERPOSE(observe_type_aligned_alloc, malloc_type_aligned_alloc),
    INTERPOSE(observe_type_posix_memalign, malloc_type_posix_memalign),
    INTERPOSE(observe_type_zone_malloc, malloc_type_zone_malloc),
    INTERPOSE(observe_type_zone_calloc, malloc_type_zone_calloc),
    INTERPOSE(observe_type_zone_realloc, malloc_type_zone_realloc),
    INTERPOSE(observe_type_zone_free, malloc_type_zone_free),
    INTERPOSE(observe_type_zone_valloc, malloc_type_zone_valloc),
    INTERPOSE(observe_type_zone_memalign, malloc_type_zone_memalign),
    INTERPOSE(observe_type_zone_options, malloc_type_zone_malloc_with_options),
};
