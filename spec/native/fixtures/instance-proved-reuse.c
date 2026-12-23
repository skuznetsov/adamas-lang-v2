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

static void **weak;
static uintptr_t encoded[8];
static int first_slot[8];
static int allocations, publications, choice;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) exit(12);
}

static int object_id(void *value) {
  if (!value) return -1;
  for (int i = allocations - 1; i >= 0; --i)
    if (encoded[i] == ~(uintptr_t)value) return i;
  fputs("unknown root object\n", stderr);
  exit(13);
}

static void expect_slot(int slot, int id, const char *phase) {
  if (slot < 0 || (size_t)slot >= adamas_spec_root_count()) exit(23);
  int actual = object_id(adamas_spec_root_slots()[slot]);
  if (actual != id || (id >= 0 && !weak[id])) {
    fprintf(stderr, "%s: slot %d contains %d, expected %d\n", phase, slot, actual, id);
    exit(23);
  }
}

static void check_roots(void) {
  for (size_t i = 0; i < adamas_spec_root_count(); ++i) {
    int id = object_id(adamas_spec_root_slots()[i]);
    if (id >= 0 && !weak[id]) exit(13);
  }
}

/* The first factory proves both alternatives. The wide factory exhausts
   replay and must retain every alternative through its final use. */
static void expect_before_last(void) {
  int selected = choice > 30 ? 1 : 2;
  int discarded = choice > 30 ? 2 : 1;
  expect_slot(first_slot[0], 0, "owner before last");
  expect_slot(first_slot[selected], selected, "selected before last");
  expect_slot(first_slot[discarded], -1, "proved donor before last");
  for (int id = 3; id < 7; ++id)
    expect_slot(first_slot[id], id, "conservative wide before last");
}

void adamas_spec_root_event(void **slot) {
  uintptr_t offset = (uintptr_t)slot - (uintptr_t)adamas_spec_root_slots();
  if (offset % sizeof(*slot) || offset / sizeof(*slot) >= adamas_spec_root_count()) exit(15);
  int index = (int)(offset / sizeof(*slot));
  int id = object_id(*slot);
  if (id >= 0) {
    if (first_slot[id] >= 0) exit(18);
    first_slot[id] = index;
    ++publications;
    if (id == 7) {
      int donor = first_slot[choice > 30 ? 2 : 1];
      if (index != donor) {
        fprintf(stderr, "last used slot %d, expected proved donor %d\n", index, donor);
        exit(21);
      }
    }
  }
  collect();
  check_roots();
  if (id == 7) {
    expect_slot(first_slot[choice > 30 ? 1 : 2], choice > 30 ? 1 : 2, "selected after publication");
    expect_slot(first_slot[7], 7, "borrower after publication");
    for (int i = 3; i < 7; ++i) expect_slot(first_slot[i], i, "conservative wide after publication");
  }
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= 8) exit(16);
  if (allocations == 7) expect_before_last();
  collect();
  check_roots();
  if (allocations == 7) expect_before_last();
  void *object = GC_malloc(bytes + 128 * allocations);
  if (!object) exit(16);
  int id = allocations++;
  encoded[id] = ~(uintptr_t)object;
  weak[id] = object;
  if (GC_general_register_disappearing_link(&weak[id], object) != 0) exit(17);
  return object;
}

void adamas_spec_finish(void) {
  if (allocations != 8 || publications != 8) exit(18);
  for (size_t i = 0; i < adamas_spec_root_count(); ++i)
    if (adamas_spec_root_slots()[i]) exit(18);
  collect();
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  choice = atoi(argv[1]);
  for (int i = 0; i < 8; ++i) first_slot[i] = -1;
  GC_init();
  weak = GC_malloc_atomic_uncollectable(8 * sizeof(*weak));
  if (!weak) return 3;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status != 0) return 4;
  collect();
  for (int i = 0; i < allocations; ++i) {
    if (weak[i]) {
      fprintf(stderr, "object %d survived worker exit\n", i);
      return 19;
    }
  }
  puts("all proved roots collected");
  return 0;
}
