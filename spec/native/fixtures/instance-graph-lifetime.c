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

static uintptr_t objects[4]; /* Complemented so the observer cannot root them. */
static void **weak_links;
static size_t allocated, published, roots;
static int overwritten;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) {
    fputs("forced collection did not run\n", stderr);
    exit(12);
  }
}

static void check_slots(const int *expected, const char *boundary) {
  void **slots = adamas_spec_root_slots();
  for (size_t slot = 0; slot < roots; ++slot) {
    int object = expected[slot];
    if ((object < 0 && slots[slot] != NULL) ||
        (object >= 0 && objects[object] != ~(uintptr_t)slots[slot])) {
      fprintf(stderr, "invalid slot %zu at %s %zu\n", slot, boundary, allocated);
      exit(13);
    }
    if (object >= 0 && !weak_links[object]) {
      fputs("live graph object disappeared\n", stderr);
      exit(15);
    }
  }
}

/* The fourth allocation is after the definite overwrite. Slot 1 must be
   available for reuse unless the old getter result is still live. */
void *adamas_spec_allocate(size_t bytes) {
  static const int before[][4] = {
    {-1, -1, -1, -1}, {0, -1, -1, -1}, {0, 1, -1, -1}
  };
  static const int overwritten_plain[] = {0, -1, 2, -1};
  static const int overwritten_saved[] = {0, 1, 2, -1};
  if (allocated >= 4 || (allocated == 3 && !overwritten)) exit(14);
  const int *expected = allocated < 3 ? before[allocated] :
    (roots == 3 ? overwritten_plain : overwritten_saved);
  check_slots(expected, "allocation");
  collect();
  check_slots(expected, "collection");
  void *object = GC_malloc(bytes + 128 * allocated);
  if (!object) exit(16);
  uintptr_t encoded = ~(uintptr_t)object;
  for (size_t i = 0; i < allocated; ++i) {
    if (objects[i] == encoded) {
      fputs("reused object address\n", stderr);
      exit(16);
    }
  }
  objects[allocated] = encoded;
  weak_links[allocated] = object;
  if (GC_general_register_disappearing_link(&weak_links[allocated], object) != 0) exit(17);
  ++allocated;
  return object;
}

/* Called immediately before the second setter, while the old edge exists. */
void adamas_spec_before_overwrite(void) {
  static const int expected[] = {0, 1, 2, -1};
  if (allocated != 3 || overwritten) exit(18);
  check_slots(expected, "overwrite");
  overwritten = 1;
}

void adamas_spec_published(void) {
  static const int after[][4] = {
    {0, -1, -1, -1}, {0, 1, -1, -1}, {0, 1, 2, -1}
  };
  static const int plain[] = {0, 3, 2, -1};
  static const int saved[] = {0, 1, 2, 3};
  if (published >= 4 || allocated != published + 1) exit(18);
  const int *expected = published < 3 ? after[published] : (roots == 3 ? plain : saved);
  check_slots(expected, "publication");
  collect();
  check_slots(expected, "published collection");
  ++published;
}

void adamas_spec_finish(void) {
  static const int empty[] = {-1, -1, -1, -1};
  if (allocated != 4 || published != 4 || !overwritten) exit(18);
  check_slots(empty, "exit");
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(void) {
  roots = adamas_spec_root_count();
  if (roots != 3 && roots != 4) return 2;
  GC_init();
  weak_links = GC_malloc_atomic_uncollectable(4 * sizeof(*weak_links));
  if (!weak_links) return 3;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status != 0) return 4;
  /* The worker stack is gone; weak storage is atomic. */
  collect();
  for (size_t i = 0; i < allocated; ++i) {
    if (weak_links[i]) {
      fprintf(stderr, "graph object %zu survived worker exit\n", i);
      return 19;
    }
  }
  puts("all graph links collected");
  return 0;
}
