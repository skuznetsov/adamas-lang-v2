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
static uintptr_t encoded[7];
static int first_slot[7];
static int allocations, publications, choice, picked, observed;
static size_t roots;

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

static void check_roots(void) {
  void **slots = adamas_spec_root_slots();
  for (size_t i = 0; i < roots; ++i) {
    int id = object_id(slots[i]);
    if (id >= 0 && !weak[id]) exit(13);
  }
}

void adamas_spec_root_event(void **slot) {
  void **slots = adamas_spec_root_slots();
  uintptr_t offset = (uintptr_t)slot - (uintptr_t)slots;
  if (offset % sizeof(*slot) || offset / sizeof(*slot) >= roots) exit(15);
  int id = object_id(*slot);
  int index = (int)(offset / sizeof(*slot));
  if (id >= 0) {
    if (first_slot[id] >= 0) exit(18);
    first_slot[id] = index;
    ++publications;
    if (id == 5 || id == 6) {
      int unselected = choice > 30 ? 3 : 1;
      int expected = first_slot[unselected + id - 5];
      if (index != expected) {
        fprintf(stderr, "factory object %d used slot %d, expected %d\n", id, index, expected);
        exit(21);
      }
    }
  }
  /* Collect even between the two publications in the second factory. */
  collect();
  check_roots();
}

/* The donor must have been cleared before entering the next factory.
   A collection alone cannot establish this with a conservative collector. */
static void expect_slot(int index, int id, const char *phase) {
  if (index < 0 || (size_t)index >= roots) exit(23);
  int actual = object_id(adamas_spec_root_slots()[index]);
  if (actual != id) {
    fprintf(stderr, "%s: slot %d contains object %d, expected %d\n",
            phase, index, actual, id);
    exit(23);
  }
}

static void expect_factory_entry(void) {
  int selected = choice > 30 ? 1 : 3;
  int unselected = choice > 30 ? 3 : 1;
  expect_slot(first_slot[0], 0, "owner");
  expect_slot(first_slot[selected], selected, "selected owner");
  expect_slot(first_slot[selected + 1], selected + 1, "selected child");
  expect_slot(first_slot[unselected], allocations == 5 ? -1 : 5, "first donor");
  expect_slot(first_slot[unselected + 1], -1, "second donor");
}

/* The caller must retire the other borrower before reading the selected
   result. Waiting until final cleanup could mask a missing branch clear. */
void adamas_spec_first_read(void) {
  if (observed++) return;
  if (publications != 7 || (picked != 5 && picked != 6)) exit(24);
  collect();
  expect_slot(first_slot[picked], picked, "selected borrower");
  expect_slot(first_slot[picked == 5 ? 6 : 5], -1, "unselected borrower");
  check_roots();
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= 7) exit(16);
  if (allocations == 5 || allocations == 6) expect_factory_entry();
  collect();
  if (allocations == 5 || allocations == 6) expect_factory_entry();
  check_roots();
  void *object = GC_malloc(bytes + 128 * allocations);
  if (!object) exit(16);
  int id = allocations++;
  encoded[id] = ~(uintptr_t)object;
  weak[id] = object;
  if (GC_general_register_disappearing_link(&weak[id], object) != 0) exit(17);
  return object;
}

void adamas_spec_finish(void) {
  if (allocations != 7 || publications != 7) exit(18);
  if (picked && !observed) exit(24);
  for (size_t i = 0; i < roots; ++i)
    if (adamas_spec_root_slots()[i]) exit(18);
  collect();
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 2 && argc != 3) return 2;
  choice = atoi(argv[1]);
  if (argc == 3) picked = atoi(argv[2]);
  roots = adamas_spec_root_count();
  if (roots != 5) return 3;
  for (int i = 0; i < 7; ++i) first_slot[i] = -1;
  GC_init();
  weak = GC_malloc_atomic_uncollectable(7 * sizeof(*weak));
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
  puts("all factory roots collected");
  return 0;
}
