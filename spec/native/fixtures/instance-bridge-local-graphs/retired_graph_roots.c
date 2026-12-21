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

enum { PHYSICAL_OBJECTS = 3 };
static void **weak;
static unsigned requests, refuse;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) exit(12);
}

void *adamas_spec_allocate(size_t bytes) {
  if (bytes != 16 || requests >= PHYSICAL_OBJECTS) exit(15);
  void **slots = adamas_spec_root_slots();
  for (unsigned i = 0; i < PHYSICAL_OBJECTS; ++i) {
    if (slots[i] != (i < requests ? weak[i] : NULL)) {
      fprintf(stderr, "invalid root %u before request %u\n", i, requests + 1);
      exit(8);
    }
  }
  if (requests) collect();
  unsigned slot = requests++;
  if (requests == refuse) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  void *object = GC_malloc(bytes);
  if (!object) exit(5);
  weak[slot] = object;
  if (GC_general_register_disappearing_link(&weak[slot], object) != 0) exit(5);
  return object;
}

static void *run_program(void *status) {
  *(int *)status = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 3) return 2;
  refuse = (unsigned)strtoul(argv[1], NULL, 10);
  int drop_roots = atoi(argv[2]);
  setvbuf(stdout, NULL, _IONBF, 0);
  GC_init();
  weak = GC_malloc_atomic_uncollectable(PHYSICAL_OBJECTS * sizeof(*weak));
  if (!weak) return 5;
  for (unsigned i = 0; i < PHYSICAL_OBJECTS; ++i) weak[i] = NULL;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status || requests != PHYSICAL_OBJECTS) return 6;

  /* The producer's stack and registers are gone before this collection.
     Weak links live in atomic storage and cannot keep objects alive. */
  if (drop_roots) {
    void **slots = adamas_spec_root_slots();
    slots[PHYSICAL_OBJECTS - 1] = NULL;
  }
  collect();
  if (drop_roots) {
    if (!weak[0] || !weak[1] || weak[2]) return 10;
    fputs("lost physical object 2\n", stderr);
    return 7;
  }
  for (unsigned i = 0; i < PHYSICAL_OBJECTS; ++i) {
    if (!weak[i]) {
      fprintf(stderr, "lost physical object %u\n", i);
      return 7;
    }
  }
  void **slots = adamas_spec_root_slots();
  for (unsigned i = 0; i < PHYSICAL_OBJECTS; ++i) {
    if (slots[i] != weak[i]) return 8;
    for (unsigned j = 0; j < i; ++j) if (slots[i] == slots[j]) return 8;
  }
  /* The first two surviving nodes form a cycle; the last links to itself. */
  const unsigned targets[] = {1, 0, 2};
  const int32_t values[] = {10, 23, 99};
  for (unsigned i = 0; i < PHYSICAL_OBJECTS; ++i) {
    const int32_t *header = slots[i];
    const void *const *link = (const void *const *)((const char *)slots[i] + 8);
    if (header[1] != values[i] || *link != slots[targets[i]]) return 9;
  }
  fprintf(stderr, "physical roots preserved %u\n", requests);
  return 0;
}
