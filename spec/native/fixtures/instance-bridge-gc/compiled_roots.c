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

enum { ROOT_SLOT_COUNT = 3 };

static void **first_weak;
static int first_link_registered;
static unsigned program_allocations;
static unsigned first_bad_allocation;
static int first_bad_slot;

static int invalid_prior_slot(unsigned prior_count) {
  struct counter **slots = adamas_spec_root_slots();
  for (unsigned slot = 0; slot < prior_count; ++slot) {
    struct counter *root = slots[slot];
    if (!root || (slot == 0 && root != *first_weak)) {
      return (int)slot;
    }
    for (unsigned previous = 0; previous < slot; ++previous) {
      if (slots[previous] == root) {
        return (int)slot;
      }
    }
  }
  return -1;
}

void *adamas_spec_allocate(size_t bytes) {
  ++program_allocations;
  if (!first_bad_allocation && program_allocations <= ROOT_SLOT_COUNT) {
    int slot = invalid_prior_slot(program_allocations - 1);
    if (slot >= 0) {
      first_bad_allocation = program_allocations;
      first_bad_slot = slot;
    }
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
  if (program_allocations != ROOT_SLOT_COUNT) {
    fprintf(stderr, "expected %d program allocations, got %u\n", ROOT_SLOT_COUNT, program_allocations);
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
  if (first_bad_allocation) {
    fprintf(stderr, "invalid root slot %d before allocation %u\n", first_bad_slot, first_bad_allocation);
    return 9;
  }
  return 0;
}
