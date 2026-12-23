#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

void GC_init(void);
void *GC_malloc(size_t);
void *GC_malloc_atomic_uncollectable(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);
int GC_general_register_disappearing_link(void **, const void *);
int GC_pthread_create(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
int GC_pthread_join(pthread_t, void **);

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
size_t adamas_spec_root_count(void);

static uintptr_t addresses[5];
static void **weak_links;
static size_t allocated, published, roots;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) {
    fputs("collection did not run\n", stderr);
    exit(12);
  }
}

/* Each row describes the physical slots at an observed boundary.
   Addresses are complemented so the observer itself cannot root objects. */
static void check_slots(const int expected[3], const char *boundary) {
  void **slots = adamas_spec_root_slots();
  for (size_t slot = 0; slot < roots; ++slot) {
    int generation = expected[slot];
    if ((generation < 0 && slots[slot] != NULL) ||
        (generation >= 0 && addresses[generation] != ~(uintptr_t)slots[slot])) {
      fprintf(stderr, "invalid slot %zu at %s %zu\n", slot, boundary, allocated);
      exit(13);
    }
    if (generation >= 0 && !weak_links[generation]) {
      fputs("live generation disappeared\n", stderr);
      exit(15);
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  static const int simple[][3] = {{-1, -1, -1}, {0, -1, -1}, {-1, 1, -1}};
  static const int method[][3] = {{-1, -1, -1}, {0, -1, -1}, {0, 1, -1}, {0, -1, -1}, {0, 3, -1}};
  if (allocated >= (roots == 2 ? 3u : 5u)) exit(14);
  const int *before = roots == 2 ? simple[allocated] : method[allocated];
  check_slots(before, "allocation");
  collect();
  check_slots(before, "collection");

  /* Different size classes keep successive generations distinguishable even
     when a retired generation has already been collected. */
  void *object = GC_malloc(bytes + 128 * allocated);
  if (!object) exit(16);
  uintptr_t encoded = ~(uintptr_t)object;
  for (size_t i = 0; i < allocated; ++i) {
    if (addresses[i] == encoded) {
      fputs("reused object address\n", stderr);
      exit(16);
    }
  }
  addresses[allocated] = encoded;
  weak_links[allocated] = object;
  if (GC_general_register_disappearing_link(&weak_links[allocated], object) != 0) exit(17);
  ++allocated;
  return object;
}

/* Called immediately after the emitted volatile publication. */
void adamas_spec_published(void) {
  static const int simple[][3] = {{0, -1, -1}, {0, 1, -1}, {2, 1, -1}};
  static const int method[][3] = {{0, -1, -1}, {0, 1, -1}, {0, 1, 2}, {0, 3, -1}, {0, 3, 4}};
  if (published >= (roots == 2 ? 3u : 5u) || allocated != published + 1) exit(18);
  const int *after = roots == 2 ? simple[published] : method[published];
  check_slots(after, "publication");
  collect();
  check_slots(after, "published collection");
  ++published;
}

void adamas_spec_finish(void) {
  static const int empty[] = {-1, -1, -1};
  if (allocated != (roots == 2 ? 3u : 5u) || published != allocated) exit(18);
  check_slots(empty, "exit");
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(void) {
  roots = adamas_spec_root_count();
  if (roots != 2 && roots != 3) return 2;
  GC_init();
  weak_links = GC_malloc_atomic_uncollectable(5 * sizeof(*weak_links));
  if (!weak_links) return 3;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status != 0) return 4;

  /* The worker stack is gone. No raw object addresses have been read here. */
  collect();
  for (size_t i = 0; i < allocated; ++i) {
    if (weak_links[i]) {
      fprintf(stderr, "generation %zu survived worker exit\n", i);
      return 19;
    }
  }
  puts("all generations collected");
  return 0;
}
