#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* Probe-only declarations for the manifest-pinned arm64 collector. */
void GC_init(void);
void *GC_malloc(size_t);
void *GC_malloc_atomic(size_t);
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

struct holder {
  int32_t class_id;
  struct counter *item;
};

enum { ROOT_SLOT_COUNT = 3 };

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);

static void **weak_links;
static unsigned program_allocations;
static int atomic_holder_mode;
static int allocation_failed;
static int weak_link_failed;
static int roots_verified;
static int roots_cleared;
static int program_status = -1;

static void *volatile *root_slots(void) {
  return (void *volatile *)adamas_spec_root_slots();
}

void *adamas_spec_allocate(size_t bytes) {
  unsigned allocation_number = ++program_allocations;
  void *object;
  if (atomic_holder_mode && allocation_number == ROOT_SLOT_COUNT) {
    object = GC_malloc_atomic(bytes);
  } else {
    object = GC_malloc(bytes);
  }
  if (!object) {
    allocation_failed = 1;
    return NULL;
  }

  if (allocation_number <= ROOT_SLOT_COUNT) {
    unsigned slot = allocation_number - 1;
    weak_links[slot] = object;
    if (GC_general_register_disappearing_link(&weak_links[slot], object) != 0) {
      weak_link_failed = 1;
    }
  }
  return object;
}

static void *run_program(void *opaque) {
  (void)opaque;
  program_status = adamas_spec_program();

  void *volatile *slots = root_slots();
  if (!slots || program_status != 0 || allocation_failed || weak_link_failed ||
      program_allocations != ROOT_SLOT_COUNT) {
    return NULL;
  }

  for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
    void *object = slots[slot];
    if (!object || object != weak_links[slot]) {
      return NULL;
    }
  }
  struct counter *unretained_counter = slots[0];
  struct counter *retained_counter = slots[1];
  struct holder *retaining_holder = slots[2];
  if (unretained_counter->value != 11 || retained_counter->value != 37 ||
      retaining_holder->item != retained_counter) {
    return NULL;
  }
  roots_verified = 1;

  /* The source has finished using both counters; keep only the Holder rooted. */
  slots[0] = NULL;
  slots[1] = NULL;
  roots_cleared = slots[0] == NULL && slots[1] == NULL && slots[2] != NULL;
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 2 || (strcmp(argv[1], "intact") != 0 &&
                    strcmp(argv[1], "atomic-holder") != 0)) {
    fprintf(stderr, "usage: %s intact|atomic-holder\n", argv[0]);
    return 2;
  }
  atomic_holder_mode = strcmp(argv[1], "atomic-holder") == 0;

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
  if (GC_pthread_create(&worker, NULL, run_program, NULL) != 0) {
    fputs("could not create GC-managed program thread\n", stderr);
    return 4;
  }
  if (GC_pthread_join(worker, NULL) != 0) {
    fputs("could not join GC-managed program thread\n", stderr);
    return 4;
  }
  if (program_status != 0 || allocation_failed || weak_link_failed) {
    fputs("program or weak-link registration failed\n", stderr);
    return 4;
  }
  if (program_allocations != ROOT_SLOT_COUNT) {
    fprintf(stderr, "expected %u program allocations, got %u\n",
            (unsigned)ROOT_SLOT_COUNT, program_allocations);
    return 5;
  }
  if (!roots_verified || !roots_cleared) {
    fputs("program roots were not verified and cleared\n", stderr);
    return 5;
  }

  /* Collect after the worker exits and before loading any root or weak-link values. */
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() <= before) {
    fputs("forced collection did not advance GC counter\n", stderr);
    return 6;
  }

  if (weak_links[0]) {
    fputs("unreferenced Counter 11 survived after collection\n", stderr);
    return 8;
  }
  if (!weak_links[2]) {
    fputs("Holder lost after collection\n", stderr);
    return 8;
  }
  if (!weak_links[1]) {
    fputs("retained object lost after collection\n", stderr);
    return 7;
  }

  void *volatile *slots = root_slots();
  struct holder *retained_holder = weak_links[2];
  struct counter *retained_counter = weak_links[1];
  if (!slots || slots[0] != NULL || slots[1] != NULL ||
      slots[2] != retained_holder || retained_holder->item != retained_counter ||
      retained_counter->value != 37) {
    fputs("retained Holder or Counter root was corrupted\n", stderr);
    return 8;
  }

  printf("retained %d\n", retained_holder->item->value);
  return 0;
}
