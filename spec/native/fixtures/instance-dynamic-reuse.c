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
static int allocations, publications, choice, retired;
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

/* The selected owner and its child are determined by the source condition.
   Object identities follow allocation order, independent of physical layout. */
static void expect_roots(int borrowers, const char *phase) {
  int selected = choice > 30 ? 1 : 3;
  int present[8] = {0};
  void **slots = adamas_spec_root_slots();
  for (size_t i = 0; i < roots; ++i) {
    int id = object_id(slots[i]);
    if (id >= 0) ++present[id];
  }
  for (int id = 0; id < 8; ++id) {
    int expected = id == 0 || id == selected || id == selected + 1 ||
                   (id >= 5 && id < 5 + borrowers);
    if (present[id] != expected) {
      fprintf(stderr, "%s: object %d has %d roots, expected %d\n",
              phase, id, present[id], expected);
      exit(14);
    }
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
    ++publications;
    if (first_slot[id] >= 0) exit(18);
    first_slot[id] = index;
    if (id == 5 || id == 6) {
      /* Only the unselected owner's and child's slots may be lent. */
      int unselected = choice > 30 ? 3 : 1;
      if ((index != first_slot[unselected] && index != first_slot[unselected + 1]) ||
          (id == 6 && index == first_slot[5])) {
        fprintf(stderr, "borrower %d used slot %d, expected distinct slots %d and %d\n",
                id, index, first_slot[unselected], first_slot[unselected + 1]);
        exit(21);
      }
    }
    if (id == 7) expect_roots(3, "after final publication");
  } else if (publications == 8 && retired < 3) {
    /* Both borrowers retire before the ordinary extra root. The later
       static donor cleanup must not mask a missing dynamic clear. */
    if (index != first_slot[5 + retired]) {
      fprintf(stderr, "expected retirement of object %d, cleared slot %d\n",
              5 + retired, index);
      exit(22);
    }
    ++retired;
  }
  collect();
  check_roots();
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= 8) exit(16);
  if (allocations >= 5) expect_roots(allocations - 5, "before allocation");
  collect();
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
  if (allocations != 8 || publications != 8 || retired != 3) exit(18);
  for (size_t i = 0; i < roots; ++i)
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
  roots = adamas_spec_root_count();
  if (roots != 6) return 3;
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
  puts("all dynamic roots collected");
  return 0;
}
