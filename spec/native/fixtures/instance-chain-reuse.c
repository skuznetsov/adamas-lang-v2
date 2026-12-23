#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
static uintptr_t encoded[9];
static int first_slot[9];
static int allocations, publications, choice, second, reopen, conservative;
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

/* Check addresses as well as reachability. A conservative stack may retain
   objects whose root slots were never cleared. */
static void expect_slot(int index, int id, const char *phase) {
  if (index < 0 || (size_t)index >= roots) exit(23);
  int actual = object_id(adamas_spec_root_slots()[index]);
  if (actual != id) {
    fprintf(stderr, "%s: slot %d contains object %d, expected %d\n",
            phase, index, actual, id);
    exit(23);
  }
}

static void expect_entry(void) {
  int selected = choice > 30 ? 1 : 3;
  int unselected = choice > 30 ? 3 : 1;
  int b_selected = second > 70 ? 5 : 6;
  expect_slot(first_slot[0], 0, "owner");
  expect_slot(first_slot[selected], selected, "selected A");
  expect_slot(first_slot[selected + 1], selected + 1, "selected A child");
  if (allocations == 5) {
    expect_slot(first_slot[unselected], -1, "A donor");
    expect_slot(first_slot[unselected + 1], -1, "A donor child");
  } else if (allocations == 6) {
    expect_slot(first_slot[5], 5, "first B publication");
    int other = first_slot[5] == first_slot[unselected] ? unselected + 1 : unselected;
    expect_slot(first_slot[other], -1, "remaining A donor");
  } else if (allocations == 7) {
    expect_slot(first_slot[b_selected], b_selected, "selected B");
    expect_slot(first_slot[b_selected == 5 ? 6 : 5], -1, "B donor");
  } else if (allocations == 8 && reopen) {
    /* C has cleared its borrowed slot. B and A remain rooted. */
    expect_slot(first_slot[b_selected], b_selected, "live selected B");
    expect_slot(first_slot[7], -1, "expired C");
  }
  check_roots();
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
      int donor = choice > 30 ? 3 : 1;
      if ((index != first_slot[donor] && index != first_slot[donor + 1]) ||
          (id == 6 && index == first_slot[5])) {
        fprintf(stderr, "B object %d used slot %d, expected distinct A slots %d and %d\n",
                id, index, first_slot[donor], first_slot[donor + 1]);
        exit(21);
      }
    } else if (id == 7) {
      int donor = first_slot[second > 70 ? 6 : 5];
      if (conservative) {
        for (int prior = 0; prior < 7; ++prior) {
          if (index == first_slot[prior]) {
            fprintf(stderr, "static C reused object %d slot %d\n", prior, index);
            exit(21);
          }
        }
      } else if (index != donor) {
        fprintf(stderr, "C used slot %d, expected B donor %d\n", index, donor);
        exit(21);
      }
    } else if (id == 8) {
      int donor = first_slot[7];
      if (index != donor || index == first_slot[second > 70 ? 5 : 6]) {
        fprintf(stderr, "D used slot %d, expected expired C donor %d\n", index, donor);
        exit(21);
      }
    }
  }
  collect();
  check_roots();
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= (reopen ? 9 : 8)) exit(16);
  if (allocations >= 5) expect_entry();
  collect();
  if (allocations >= 5) expect_entry();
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
  if (allocations != (reopen ? 9 : 8) || publications != allocations) exit(18);
  for (size_t i = 0; i < roots; ++i)
    if (adamas_spec_root_slots()[i]) exit(18);
  collect();
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 3 && argc != 4) return 2;
  choice = atoi(argv[1]);
  second = atoi(argv[2]);
  reopen = argc == 4 && strcmp(argv[3], "reopen") == 0;
  conservative = argc == 4 && strcmp(argv[3], "static") == 0;
  roots = adamas_spec_root_count();
  if (roots != (conservative ? 6 : 5)) {
    fprintf(stderr, "expected %d roots, got %zu\n", conservative ? 6 : 5, roots);
    return 3;
  }
  for (int i = 0; i < 9; ++i) first_slot[i] = -1;
  GC_init();
  weak = GC_malloc_atomic_uncollectable(9 * sizeof(*weak));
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
  puts("all chain roots collected");
  return 0;
}
