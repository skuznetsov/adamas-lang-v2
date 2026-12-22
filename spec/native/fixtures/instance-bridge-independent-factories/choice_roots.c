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

enum { OBJECTS = 11 };
static void **weak;
static unsigned requests, probe;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) exit(12);
}

/* Placement can reorder roots. Check membership without assuming slot order. */
static int prior_slots_valid(void) {
  void **slots = adamas_spec_root_slots();
  for (unsigned i = 0; i < requests; ++i) {
    if (!weak[i]) return 0;
    size_t j = 0;
    for (; j < OBJECTS; ++j) if (slots[j] == weak[i]) break;
    if (j == OBJECTS) return 0;
  }
  return 1;
}

void *adamas_spec_allocate(size_t bytes) {
  if (!bytes || requests >= OBJECTS || adamas_spec_root_count() != OBJECTS) exit(15);
  if (!prior_slots_valid()) {
    fprintf(stderr, "invalid prior root before request %u\n", requests + 1);
    exit(8);
  }
  if (requests) collect();
  unsigned index = requests++;
  void *object = GC_malloc(bytes);
  if (!object) exit(5);
  weak[index] = object;
  if (GC_general_register_disappearing_link(&weak[index], object) != 0) exit(5);
  return object;
}

static void *run_program(void *status) {
  *(int *)status = adamas_spec_program();
  if (requests != OBJECTS || !prior_slots_valid()) exit(8);
  if (probe == 1) {
    /* The final node links only to itself. Remove its root before this thread exits. */
    void **slots = adamas_spec_root_slots();
    for (size_t i = 0; i < OBJECTS; ++i) if (slots[i] == weak[OBJECTS - 1]) slots[i] = NULL;
  }
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  probe = (unsigned)strtoul(argv[1], NULL, 10);
  if (probe > 1) return 2;
  setvbuf(stdout, NULL, _IONBF, 0);
  GC_init();
  weak = GC_malloc_atomic_uncollectable(OBJECTS * sizeof(*weak));
  if (!weak) return 5;
  for (unsigned i = 0; i < OBJECTS; ++i) weak[i] = NULL;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status || requests != OBJECTS) return 6;

  /* The worker stack is gone and the atomic weak array cannot retain objects. */
  collect();
  if (adamas_spec_root_count() != OBJECTS) return 8;
  for (unsigned i = 0; i < OBJECTS; ++i) {
    if (probe == 1 && i == OBJECTS - 1) {
      if (weak[i]) return 10;
      continue;
    }
    if (!weak[i]) {
      fprintf(stderr, "lost physical object %u\n", i);
      return 7;
    }
    for (unsigned j = 0; j < i; ++j) if (weak[i] == weak[j]) return 8;
  }
  if (probe == 1) {
    fprintf(stderr, "lost unrooted physical object %u\n", OBJECTS - 1);
    return 7;
  }
  if (!prior_slots_valid()) return 8;
  fprintf(stderr, "independent factory roots preserved %u\n", requests);
  return 0;
}
