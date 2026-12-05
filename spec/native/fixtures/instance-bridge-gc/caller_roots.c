#define _DARWIN_C_SOURCE
#include <stdbool.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>

/* Probe-only declarations for the manifest-pinned arm64 collector. */
void GC_init(void);
void *GC_malloc(size_t);
void *GC_malloc_atomic_uncollectable(size_t);
void GC_add_roots(void *, void *);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);
int GC_general_register_disappearing_link(void **, const void *);
int GC_pthread_create(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
int GC_pthread_join(pthread_t, void **);

struct object {
  int32_t value;
};

struct call {
  struct object **slot;
  void **weak_first;
  int32_t value;
  bool collect;
  bool did_collect;
  bool first_survived;
  bool installed;
};

static void *produce(void *opaque) {
  struct call *call = opaque;
  if (call->collect) {
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    call->did_collect = GC_get_gc_no() != before;
    call->first_survived = *call->weak_first != NULL;
  }

  struct object *object = GC_malloc(sizeof(*object));
  if (!object) {
    return NULL;
  }
  object->value = call->value;
  if (!call->collect) {
    *call->weak_first = object;
    if (GC_general_register_disappearing_link(call->weak_first, object) != 0) {
      return NULL;
    }
  }
  *call->slot = object;
  call->installed = true;
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 2 || (strcmp(argv[1], "rooted") && strcmp(argv[1], "unrooted"))) {
    return 2;
  }
  bool rooted = strcmp(argv[1], "rooted") == 0;
  GC_init();

  /* The mapped slots are outside the collector's static roots and heap. */
  struct object **slots = mmap(NULL, 2 * sizeof(*slots), PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANON, -1, 0);
  void **weak_first = GC_malloc_atomic_uncollectable(sizeof(*weak_first));
  if (slots == MAP_FAILED || !weak_first) {
    fputs("could not allocate root slots or weak link\n", stderr);
    return 3;
  }
  if (rooted) {
    GC_add_roots(slots, slots + 2);
  }

  struct call first = { .slot = slots, .weak_first = weak_first, .value = 11 };
  struct call second = {
    .slot = slots + 1, .weak_first = weak_first, .value = 37, .collect = true,
  };
  pthread_t worker;
  /* Joining drops incidental roots from the first worker's stack/registers. */
  if (GC_pthread_create(&worker, NULL, produce, &first) ||
      GC_pthread_join(worker, NULL) || !first.installed) {
    fputs("first allocation or weak-link registration failed\n", stderr);
    return 4;
  }
  if (GC_pthread_create(&worker, NULL, produce, &second) ||
      GC_pthread_join(worker, NULL) || !second.installed) {
    fputs("second allocation failed\n", stderr);
    return 5;
  }
  if (!second.did_collect) {
    fputs("forced collection did not run\n", stderr);
    return 6;
  }
  if (second.first_survived != rooted) {
    fputs(second.first_survived ? "unrooted object survived\n" : "rooted object was lost\n", stderr);
    return 7;
  }
  if (!rooted) {
    puts("collection cleared the first weak link");
    return 0;
  }
  if (!slots[0] || !slots[1] || slots[0] == slots[1] ||
      slots[0]->value != 11 || slots[1]->value != 37) {
    fputs("root slots lost distinct objects\n", stderr);
    return 8;
  }
  printf("collection preserved %d %d\n", slots[0]->value, slots[1]->value);
  return 0;
}
