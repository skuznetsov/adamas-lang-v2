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
static int allocations, choice;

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

static int rooted(int id) {
  void **slots = adamas_spec_root_slots();
  for (size_t i = 0; i < adamas_spec_root_count(); ++i)
    if (object_id(slots[i]) == id) return 1;
  return 0;
}

static void expect_root(int id, int expected, const char *phase) {
  if (rooted(id) != expected || (expected && !weak[id])) {
    fprintf(stderr, "%s: object %d rooted %d, expected %d\n",
            phase, id, rooted(id), expected);
    exit(23);
  }
}

static void check_roots(void) {
  void **slots = adamas_spec_root_slots();
  for (size_t i = 0; i < adamas_spec_root_count(); ++i) {
    int id = object_id(slots[i]);
    if (id >= 0 && !weak[id]) exit(13);
  }
}

void adamas_spec_root_event(void **slot) {
  uintptr_t offset = (uintptr_t)slot - (uintptr_t)adamas_spec_root_slots();
  if (offset % sizeof(*slot) || offset / sizeof(*slot) >= adamas_spec_root_count()) exit(15);
  collect();
  check_roots();
}

void *adamas_spec_allocate(size_t bytes) {
  if (allocations >= 8) exit(16);
  collect();
  check_roots();
  if (allocations == 5 || allocations == 7) {
    int selected = choice > 30 ? 1 : 3;
    int discarded = choice > 30 ? 3 : 1;
    expect_root(selected, 1, "selected first component");
    expect_root(selected + 1, 1, "selected first child");
    expect_root(discarded, 0, "discarded first component");
    expect_root(discarded + 1, 0, "discarded first child");
  }
  if (allocations == 7) {
    /* The interrupted second component uses the conservative lifetime: both
       alternatives stay rooted across the next allocation. */
    expect_root(5, 1, "second component");
    expect_root(6, 1, "second component");
  }
  void *object = GC_malloc(bytes + 128 * allocations);
  if (!object) exit(16);
  int id = allocations++;
  encoded[id] = ~(uintptr_t)object;
  weak[id] = object;
  if (GC_general_register_disappearing_link(&weak[id], object) != 0) exit(17);
  return object;
}

void adamas_spec_finish(void) {
  if (allocations != 8) exit(18);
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
  puts("all component roots collected");
  return 0;
}
