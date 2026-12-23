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
static uintptr_t encoded[9];
static int first_slot[9];
static int allocations, publications, reused, partial, branch, choice, shared, getter_checked;
static size_t roots;

static int selected_id(void) {
  return (partial ? 1 : 2) + (choice == 11 ? 2 : 0);
}

static int child_id(void) {
  return shared ? (partial ? 2 : 3) : selected_id() + 1;
}

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) {
    fputs("forced collection did not run\n", stderr);
    exit(12);
  }
}

/* Store only complemented addresses outside the atomic weak-link array. */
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
    if (id >= 0 && !weak[id]) {
      fprintf(stderr, "root %zu lost object %d\n", i, id);
      exit(13);
    }
  }
}

static void expect_roots(const int *expected, int count, const char *phase) {
  int present[9] = {0};
  void **slots = adamas_spec_root_slots();
  for (size_t i = 0; i < roots; ++i) {
    int id = object_id(slots[i]);
    if (id >= 0) ++present[id];
  }
  int mismatch = 0;
  for (int i = 0; i < allocations; ++i) {
    int wanted = 0;
    for (int j = 0; j < count; ++j) if (expected[j] == i) wanted = 1;
    if (present[i] != wanted) {
      fprintf(stderr, "%s: object %d has %d roots, expected %d (allocations %d)\n",
              phase, i, present[i], wanted, allocations);
      mismatch = 1;
    }
  }
  if (mismatch) exit(14);
  check_roots();
}

static void expect_selected_graph(const char *phase) {
  int expected[] = {0, selected_id(), child_id(), partial ? 4 : 5};
  expect_roots(expected, shared ? 4 : 3, phase);
}

/* Called immediately after the factory's guarded releases, before any getter. */
void adamas_spec_after_choice(void) {
  if (branch && allocations == (partial ? 5 : 7)) {
    expect_selected_graph("before selected getter");
    collect();
    check_roots();
    if (!weak[child_id()] || (shared && !weak[partial ? 4 : 5])) {
      fputs("selected graph lost a descendant before getter\n", stderr);
      exit(23);
    }
    getter_checked = 1;
  }
}

/* The call is inserted immediately after each volatile root store, including
   stores through the result-root parameter inside a factory. */
void adamas_spec_root_event(void **slot) {
  void **slots = adamas_spec_root_slots();
  uintptr_t offset = (uintptr_t)slot - (uintptr_t)slots;
  if (offset % sizeof(*slot) || offset / sizeof(*slot) >= roots) exit(15);
  int id = object_id(*slot);
  int index = (int)(offset / sizeof(*slot));
  int later = partial ? 5 : 7;
  if (id >= 0) {
    ++publications;
    if (first_slot[id] < 0) first_slot[id] = index;
    /* Direct lowering reuses a dead incoming slot. Partial lowering removes
       those nodes and reuses a retired candidate slot instead. */
    if (id >= later &&
        (first_slot[1] == index || (!partial && first_slot[6] == index))) reused = 1;
  } else if (!branch && allocations <= later) {
    /* Both candidate owners and their children must still be rooted when
       the first getter runs. Catch early clears before a null dereference. */
    int first = partial ? 1 : 2;
    for (int i = first; i < first + 4; ++i) {
      if (first_slot[i] == index) {
        fprintf(stderr, "early clear of candidate %d in slot %d\n", i, index);
        exit(20);
      }
    }
  }
  collect();
  check_roots();
}

void *adamas_spec_allocate(size_t bytes) {
  int later = partial ? 5 : 7;
  if (allocations == later) {
    static const int direct[] = {0, 2, 3, 4, 5};
    static const int scalar[] = {0, 1, 2, 3, 4};
    if (branch) {
      if (getter_checked != 1) exit(22);
      expect_selected_graph("before later allocation");
    } else {
      expect_roots(partial ? scalar : direct, 5, "before later allocation");
    }
  } else if (allocations == later + 1) {
    static const int direct[] = {0, 3, 5, 7};
    static const int scalar[] = {0, 2, 4, 5};
    if (branch) {
      int expected[] = {0, child_id(), later, partial ? 4 : 5};
      expect_roots(expected, shared ? 4 : 3, "before newest allocation");
    } else {
      expect_roots(partial ? scalar : direct, 4, "before newest allocation");
    }
  } else if (allocations > later + 1) {
    exit(16);
  }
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
  int expected = partial ? 7 : 9;
  if (allocations != expected || publications != expected || !reused) {
    fprintf(stderr, "allocation/publication/reuse mismatch %d/%d/%d\n",
            allocations, publications, reused);
    exit(18);
  }
  expect_roots(NULL, 0, "exit");
  collect();
}

static void *run_program(void *opaque) {
  *(int *)opaque = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 5) return 2;
  partial = atoi(argv[1]);
  branch = atoi(argv[2]);
  choice = atoi(argv[3]);
  shared = atoi(argv[4]);
  roots = adamas_spec_root_count();
  for (int i = 0; i < 9; ++i) first_slot[i] = -1;
  GC_init();
  weak = GC_malloc_atomic_uncollectable(9 * sizeof(*weak));
  if (!weak) return 3;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status != 0) return 4;
  /* The worker stack is gone, and the weak storage cannot retain objects. */
  collect();
  for (int i = 0; i < allocations; ++i) {
    if (weak[i]) {
      fprintf(stderr, "object %d survived worker exit\n", i);
      return 19;
    }
  }
  puts("all choice links collected");
  return 0;
}
