#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* Probe declarations for the manifest-pinned collector. */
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

enum { ALIASES = 3, PARTIAL_GRAPH = 11, FULL_GRAPH = 13 };
static uintptr_t objects[FULL_GRAPH];
static void **weak_links;
static size_t allocations, object_count;
static int expect_retained;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) {
    fputs("forced collection did not run\n", stderr);
    exit(12);
  }
}

static void check_slot(size_t slot, int object, const char *boundary) {
  void **slots = adamas_spec_root_slots();
  if ((object < 0 && slots[slot] != NULL) ||
      (object >= 0 && objects[object] != ~(uintptr_t)slots[slot])) {
    fprintf(stderr, "invalid root slot %zu at %s %zu\n", slot, boundary, allocations);
    exit(13);
  }
}

/* For the alias case, slot 0 dies before the third allocation. For the
   factory graph, every earlier slot must survive the final allocation
   after the overwrite. The projected layout preserves allocation order. */
static void check_prior_slots(const char *boundary) {
  for (size_t slot = 0; slot < object_count; ++slot) {
    int live = slot < allocations &&
               !(object_count == ALIASES && allocations == 2 && slot == 0);
    check_slot(slot, live ? (int)slot : -1, boundary);
    if (live && !weak_links[slot]) {
      fputs("live object lost during collection\n", stderr);
      exit(15);
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= object_count) exit(14);
  check_prior_slots("allocation");
  collect();
  check_prior_slots("collection");

  void *object = GC_malloc(bytes);
  if (!object) exit(16);
  objects[allocations] = ~(uintptr_t)object;
  weak_links[allocations] = object;
  if (GC_general_register_disappearing_link(&weak_links[allocations], object) != 0) {
    fputs("weak-link registration failed\n", stderr);
    exit(17);
  }
  ++allocations;
  return object;
}

/* Report a premature clear at the load, before the program dereferences it. */
void adamas_spec_check_load(void *value) {
  if (!value) {
    fprintf(stderr, "empty root read after %zu allocations\n", allocations);
    exit(20);
  }
}

/* The retained variant is a positive control for the weak-link observation. */
void adamas_spec_expect_retained(void) {
  expect_retained = 1;
}

void adamas_spec_finish(void) {
  if (allocations != object_count) exit(18);
  for (size_t slot = 0; slot < object_count; ++slot) {
    check_slot(slot, expect_retained && slot == 2 ? 2 : -1, "exit");
  }
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(void) {
  object_count = adamas_spec_root_count();
  if (object_count != ALIASES && object_count != PARTIAL_GRAPH && object_count != FULL_GRAPH) return 2;
  GC_init();
  weak_links = GC_malloc_atomic_uncollectable(object_count * sizeof(*weak_links));
  if (!weak_links) return 3;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status != 0) {
    fputs("program worker failed\n", stderr);
    return 4;
  }

  /* The worker's stack and registers are gone. Do not read any slot or weak
     link on this stack before collection. The weak storage is atomic. */
  collect();
  for (size_t i = 0; i < object_count; ++i) {
    int should_survive = expect_retained && i == 2;
    if ((weak_links[i] != NULL) != should_survive) {
      fprintf(stderr, "unexpected weak link %zu after worker exit\n", i);
      return 19;
    }
  }
  puts(expect_retained ? "retained final link" : "all links collected");
  return 0;
}
