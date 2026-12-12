#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

enum { ROOT_SLOT_COUNT = 6, FIRST_LOCAL_SLOT = 1, SECOND_LOCAL_SLOT = 4 };

static const int32_t expected_values[ROOT_SLOT_COUNT] = {7, 13, 11, 23, 17, 37};
static void **weak_links;
static unsigned program_allocations;
static int release_locals;

static int expected_empty(unsigned slot) {
  return release_locals && (slot == FIRST_LOCAL_SLOT || slot == SECOND_LOCAL_SLOT);
}

static void *allocate(size_t bytes, int fail_second_local) {
  unsigned allocated = program_allocations++;
  if (allocated >= ROOT_SLOT_COUNT || bytes != sizeof(struct counter)) {
    fprintf(stderr, "unexpected allocation %u of %zu bytes\n", allocated + 1, bytes);
    exit(5);
  }

  struct counter *volatile *slots = adamas_spec_root_slots();
  for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
    struct counter *root = slots[slot];
    int empty = slot >= allocated || expected_empty(slot);
    if (empty ? root != NULL : !root || root != weak_links[slot]) {
      fprintf(stderr, "invalid root slot %u before allocation %u\n", slot, allocated + 1);
      exit(7);
    }
  }

  if (fail_second_local && allocated == SECOND_LOCAL_SLOT) {
    return NULL;
  }
  void *object = GC_malloc(bytes);
  if (!object) {
    fputs("unexpected null from the collector\n", stderr);
    exit(5);
  }
  weak_links[allocated] = object;
  if (GC_general_register_disappearing_link(&weak_links[allocated], object) != 0) {
    fputs("could not register disappearing link\n", stderr);
    exit(5);
  }
  return object;
}

void *adamas_spec_allocate(size_t bytes) {
  return allocate(bytes, 0);
}

void *adamas_spec_refuse_second_local(size_t bytes) {
  return allocate(bytes, 1);
}

static void *run_program(void *opaque) {
  int *status = opaque;
  *status = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 1 && (argc != 2 || strcmp(argv[1], "retained") != 0)) {
    fputs("expected no arguments or retained\n", stderr);
    return 3;
  }
  release_locals = argc == 1;
  setvbuf(stdout, NULL, _IONBF, 0);
  GC_init();
  /* Atomic storage keeps the disappearing links from becoming strong roots. */
  weak_links = GC_malloc_atomic_uncollectable(sizeof(*weak_links) * ROOT_SLOT_COUNT);
  if (!weak_links) {
    fputs("could not allocate disappearing link storage\n", stderr);
    return 3;
  }
  memset(weak_links, 0, sizeof(*weak_links) * ROOT_SLOT_COUNT);

  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) != 0 ||
      GC_pthread_join(worker, NULL) != 0 || status != 0) {
    fputs("GC-managed program thread failed\n", stderr);
    return 4;
  }
  if (program_allocations != ROOT_SLOT_COUNT) {
    fprintf(stderr, "expected %u allocations, got %u\n", (unsigned)ROOT_SLOT_COUNT, program_allocations);
    return 5;
  }

  /* The main thread must avoid reading roots or weak links before GC. */
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() <= before) {
    fputs("forced collection did not advance GC counter\n", stderr);
    return 6;
  }

  struct counter *volatile *slots = adamas_spec_root_slots();
  for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
    if (expected_empty(slot)) {
      if (weak_links[slot]) {
        fprintf(stderr, "released object in slot %u survived collection\n", slot);
        return 9;
      }
      if (!slots[slot]) {
        continue;
      }
    } else {
      struct counter *root = slots[slot];
      if (root && root == weak_links[slot] && root->value == expected_values[slot]) {
        continue;
      }
    }
    fprintf(stderr, "invalid root slot %u after collection\n", slot);
    return 8;
  }
  return 0;
}
