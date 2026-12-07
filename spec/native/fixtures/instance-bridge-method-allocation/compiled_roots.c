#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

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

enum { ROOT_SLOT_COUNT = 4, RETURNED_SLOT_COUNT = 2 };

static const int32_t expected_values[ROOT_SLOT_COUNT] = {7, 11, 23, 37};
static const unsigned returned_slots[RETURNED_SLOT_COUNT] = {1, 3};

/* Atomic storage keeps these disappearing links from becoming strong roots. */
static void **weak_links;
static unsigned program_allocations;
static unsigned collection_allocation;
static unsigned handoff_count;
static unsigned first_bad_allocation;
static unsigned first_bad_slot;
static int first_bad_slot_is_future;
static unsigned first_bad_handoff;
static unsigned failed_link_allocation;
static int have_bad_handoff;
static int failed_link_registration;
static int failed_allocation;

static struct counter *volatile *root_slots(void) {
  return (struct counter *volatile *)adamas_spec_root_slots();
}

static int invalid_root_slot(unsigned prior_count) {
  struct counter *volatile *slots = root_slots();
  if (!slots) {
    return prior_count ? 0 : -1;
  }

  for (unsigned slot = 0; slot < prior_count; ++slot) {
    struct counter *root = slots[slot];
    if (!root || root != weak_links[slot]) {
      return (int)slot;
    }
  }
  for (unsigned slot = prior_count; slot < ROOT_SLOT_COUNT; ++slot) {
    if (slots[slot]) {
      return (int)slot;
    }
  }
  return -1;
}

static void *allocate(size_t bytes, int collect) {
  unsigned allocation_number = ++program_allocations;
  unsigned prior_count = allocation_number - 1;
  if (prior_count > ROOT_SLOT_COUNT) {
    prior_count = ROOT_SLOT_COUNT;
  }

  int bad_slot = invalid_root_slot(prior_count);
  if (bad_slot >= 0 && !first_bad_allocation) {
    first_bad_allocation = allocation_number;
    first_bad_slot = (unsigned)bad_slot;
    first_bad_slot_is_future = first_bad_slot >= prior_count;
  }

  if (collect) {
    if (collection_allocation) {
      fputs("unexpected second collection at an allocation\n", stderr);
      exit(6);
    }
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before) {
      fputs("forced collection at allocation did not advance GC counter\n", stderr);
      exit(6);
    }
    collection_allocation = allocation_number;
  }

  void *object = GC_malloc(bytes);
  if (!object) {
    failed_allocation = 1;
    return NULL;
  }

  if (allocation_number <= ROOT_SLOT_COUNT) {
    unsigned slot = allocation_number - 1;
    weak_links[slot] = object;
    if (GC_general_register_disappearing_link(&weak_links[slot], object) != 0 &&
        !failed_link_registration) {
      failed_link_registration = 1;
      failed_link_allocation = allocation_number;
    }
  }
  return object;
}

void *adamas_spec_allocate(size_t bytes) {
  return allocate(bytes, 0);
}

void *adamas_spec_collecting_allocate(size_t bytes) {
  return allocate(bytes, 1);
}

static void record_bad_handoff(unsigned slot) {
  if (!have_bad_handoff) {
    have_bad_handoff = 1;
    first_bad_handoff = slot;
  }
}

void adamas_spec_handoff(unsigned slot) {
  unsigned handoff_index = handoff_count++;
  if (handoff_index >= RETURNED_SLOT_COUNT || slot != returned_slots[handoff_index]) {
    record_bad_handoff(slot);
    return;
  }

  struct counter *volatile *slots = root_slots();
  if (!slots) {
    record_bad_handoff(slot);
    return;
  }

  struct counter *root = slots[slot];
  if (!root || root != weak_links[slot] || root->value != expected_values[slot]) {
    record_bad_handoff(slot);
  }
}

static void *run_program(void *opaque) {
  int *status = opaque;
  *status = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  GC_init();
  weak_links = GC_malloc_atomic_uncollectable(sizeof(*weak_links) * ROOT_SLOT_COUNT);
  if (!weak_links) {
    fputs("could not allocate weak link storage\n", stderr);
    return 3;
  }
  for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
    weak_links[slot] = NULL;
  }

  pthread_t worker;
  int program_status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &program_status) != 0) {
    fputs("could not create GC-managed program thread\n", stderr);
    return 4;
  }
  if (GC_pthread_join(worker, NULL) != 0) {
    fputs("could not join GC-managed program thread\n", stderr);
    return 4;
  }
  if (program_status != 0) {
    fprintf(stderr, "program exited with status %d\n", program_status);
    return 4;
  }
  if (failed_allocation) {
    fputs("program allocation failed\n", stderr);
    return 4;
  }
  if (failed_link_registration) {
    fprintf(stderr, "could not register weak link for allocation %u\n", failed_link_allocation);
    return 4;
  }
  if (program_allocations != ROOT_SLOT_COUNT) {
    fprintf(stderr, "expected %u program allocations, got %u\n",
            (unsigned)ROOT_SLOT_COUNT, program_allocations);
    return 5;
  }
  unsigned expected_collection = argc == 2 ? (unsigned)strtoul(argv[1], NULL, 10) : 0;
  if (collection_allocation != expected_collection) {
    fprintf(stderr, "expected collection at allocation %u, got %u\n",
            expected_collection, collection_allocation);
    return 6;
  }

  if (handoff_count < RETURNED_SLOT_COUNT) {
    record_bad_handoff(returned_slots[handoff_count]);
  }

  /* Collect after the worker exits and before loading any root slot values. */
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() <= before) {
    fputs("forced collection did not advance GC counter\n", stderr);
    return 6;
  }
  if (!weak_links[1]) {
    fputs("first returned object lost after collection\n", stderr);
    return 7;
  }

  struct counter *volatile *slots = root_slots();
  int invalid_roots = slots == NULL;
  if (slots) {
    for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
      struct counter *root = slots[slot];
      if (!root || root != weak_links[slot] || root->value != expected_values[slot]) {
        invalid_roots = 1;
      }
      for (unsigned previous = 0; root && previous < slot; ++previous) {
        if (slots[previous] == root) {
          invalid_roots = 1;
        }
      }
    }
  }
  if (invalid_roots) {
    fputs("root slots lost or corrupted after collection\n", stderr);
    return 8;
  }

  printf("collection preserved %d %d\n", slots[1]->value, slots[3]->value);
  if (first_bad_allocation) {
    if (first_bad_slot_is_future) {
      fprintf(stderr, "non-null future root slot %u before allocation %u\n",
              first_bad_slot, first_bad_allocation);
      return 11;
    }
    fprintf(stderr, "invalid root slot %u before allocation %u\n",
            first_bad_slot, first_bad_allocation);
    return 9;
  }
  if (have_bad_handoff) {
    fprintf(stderr, "invalid returned root slot %u at handoff\n", first_bad_handoff);
    return 10;
  }
  return 0;
}
