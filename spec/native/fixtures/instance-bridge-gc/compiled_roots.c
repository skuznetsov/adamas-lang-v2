#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

/* Probe-only declarations for the manifest-pinned arm64 collector. */
void GC_init(void);
void *GC_malloc(size_t);
void *GC_malloc_atomic_uncollectable(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);
int GC_general_register_disappearing_link(void **, const void *);
int GC_pthread_create(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
int GC_pthread_join(pthread_t, void **);

struct counter {
  int32_t class_id;
  int32_t value;
};

int adamas_spec_program(void);
struct counter **adamas_spec_root_slots(void);

static void **first_weak;
static int first_link_registered;
static unsigned program_allocations;
static int first_root_at_second_allocation;

void *adamas_spec_allocate(size_t bytes) {
  if (++program_allocations == 2) {
    struct counter *root = adamas_spec_root_slots()[0];
    first_root_at_second_allocation = root && root == *first_weak;
  }
  return GC_malloc(bytes);
}

void adamas_spec_watch_first(void *object) {
  *first_weak = object;
  first_link_registered = GC_general_register_disappearing_link(first_weak, object) == 0;
}

static void *run_program(void *opaque) {
  int *status = opaque;
  *status = adamas_spec_program();
  return NULL;
}

int main(void) {
  GC_init();
  first_weak = GC_malloc_atomic_uncollectable(sizeof(*first_weak));
  if (!first_weak) {
    fputs("could not allocate weak link storage\n", stderr);
    return 3;
  }

  pthread_t worker;
  int program_status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &program_status) ||
      GC_pthread_join(worker, NULL) || program_status != 0 || !first_link_registered) {
    fputs("program or weak-link registration failed\n", stderr);
    return 4;
  }
  if (program_allocations != 3) {
    fputs("expected three program allocations\n", stderr);
    return 5;
  }

  /* Collect after the worker exits and before bringing slot values onto this stack. */
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) {
    fputs("forced collection did not run\n", stderr);
    return 6;
  }
  if (!*first_weak) {
    fputs("first object lost after collection\n", stderr);
    return 7;
  }

  struct counter **slots = adamas_spec_root_slots();
  if (slots[0] != *first_weak || !slots[1] || slots[0] == slots[1] ||
      slots[0]->value != 11 || slots[1]->value != 37) {
    fputs("root slots lost distinct counters\n", stderr);
    return 8;
  }
  printf("collection preserved %d %d\n", slots[0]->value, slots[1]->value);
  if (!first_root_at_second_allocation) {
    fputs("first root missing before second allocation\n", stderr);
    return 9;
  }
  return 0;
}
