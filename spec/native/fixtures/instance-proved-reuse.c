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
static uintptr_t encoded[11];
static int first_slot[11];
static int allocations, publications, choice;
/* A second pick follows either a pair or two interleaved parent/child pairs. */
static int two_picks, striped, offset_case, offset_retire, second_choice, release_second, expected;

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
static void check_allocation_boundary(void) {
  if (offset_case) {
    if (allocations == 5) {
      expect_slot(first_slot[0], 0, "offset owner");
      expect_slot(first_slot[1], -1, "offset discarded root");
      expect_slot(first_slot[2], -1, "offset discarded child");
      expect_slot(first_slot[3], -1, "offset expired root");
      expect_slot(first_slot[4], 4, "offset saved child");
    }
    if (allocations == 7) {
      expect_slot(first_slot[0], 0, "offset owner after pick");
      expect_slot(first_slot[4], 4, "offset saved child after pick");
      expect_slot(first_slot[5], 5, "offset selected pick");
      expect_slot(first_slot[6], offset_retire ? -1 : 6, "offset discarded pick");
    }
    return;
  }
  int wide = striped ? 7 : expected - 5;
  if (allocations != wide && allocations != expected - 1 && !(striped && allocations == 5)) return;
  int selected = choice > 30 ? 1 : 2;
  int discarded = choice > 30 ? 2 : 1;
  expect_slot(first_slot[0], 0, "owner");
  expect_slot(first_slot[selected], selected, "selected");
  expect_slot(first_slot[discarded], -1, "proved donor");
  if (striped) {
    expect_slot(first_slot[selected + 2], selected + 2, "selected child");
    expect_slot(first_slot[discarded + 2], -1, "discarded child");
    if (allocations == 5) return;
  }
  if (two_picks) {
    int live = wide - (second_choice > 30 ? 2 : 1);
    int other = wide - (second_choice > 30 ? 1 : 2);
    expect_slot(first_slot[live], live, "second selected");
    expect_slot(first_slot[other], release_second ? -1 : other,
                allocations == wide ? "second discarded before wide" : "second discarded before last");
  }
  for (int id = wide; id < allocations; ++id)
    expect_slot(first_slot[id], id, "conservative wide before last");
}

void adamas_spec_root_event(void **slot) {
  uintptr_t offset = (uintptr_t)slot - (uintptr_t)adamas_spec_root_slots();
  if (offset % sizeof(*slot) || offset / sizeof(*slot) >= adamas_spec_root_count()) exit(15);
  int index = (int)(offset / sizeof(*slot));
  int id = object_id(*slot);
  if (id >= 0) {
    if (first_slot[id] >= 0) exit(18);
    if (striped && index != id) {
      fprintf(stderr, "publication %d used slot %d, expected %d\n", id, index, id);
      exit(21);
    }
    first_slot[id] = index;
    ++publications;
    if (!two_picks && !offset_case && id == 7) {
      int donor = first_slot[choice > 30 ? 2 : 1];
      if (index != donor) {
        fprintf(stderr, "last used slot %d, expected proved donor %d\n", index, donor);
        exit(21);
      }
    }
  }
  collect();
  check_roots();
  if (!two_picks && !offset_case && id == 7) {
    expect_slot(first_slot[choice > 30 ? 1 : 2], choice > 30 ? 1 : 2, "selected after publication");
    expect_slot(first_slot[7], 7, "borrower after publication");
    for (int i = 3; i < 7; ++i) expect_slot(first_slot[i], i, "conservative wide after publication");
  }
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= expected) exit(16);
  check_allocation_boundary();
  collect();
  check_roots();
  check_allocation_boundary();
  void *object = GC_malloc(bytes + 128 * allocations);
  if (!object) exit(16);
  int id = allocations++;
  encoded[id] = ~(uintptr_t)object;
  weak[id] = object;
  if (GC_general_register_disappearing_link(&weak[id], object) != 0) exit(17);
  return object;
}

void adamas_spec_finish(void) {
  if (allocations != expected || publications != expected) exit(18);
  for (size_t i = 0; i < adamas_spec_root_count(); ++i)
    if (adamas_spec_root_slots()[i]) exit(18);
  collect();
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  striped = argc == 5 && strcmp(argv[4], "striped") == 0;
  offset_retire = argc == 3 && strcmp(argv[2], "offset-retire") == 0;
  offset_case = offset_retire || (argc == 3 && strcmp(argv[2], "offset") == 0);
  if (argc != 2 && argc != 4 && !striped && !offset_case) return 2;
  choice = atoi(argv[1]);
  two_picks = argc >= 4;
  if (two_picks) {
    second_choice = atoi(argv[2]);
    release_second = atoi(argv[3]);
  }
  expected = (striped || offset_case) ? 11 : (two_picks ? 10 : 8);
  if (striped && adamas_spec_root_count() != (size_t)expected) return 3;
  for (int i = 0; i < expected; ++i) first_slot[i] = -1;
  GC_init();
  weak = GC_malloc_atomic_uncollectable(expected * sizeof(*weak));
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
