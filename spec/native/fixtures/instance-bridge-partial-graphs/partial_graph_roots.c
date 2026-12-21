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

enum { OBJECTS = 7 };
static void **weak;
enum { INTACT, BREAK_EDGE, LINKS_ONLY };
static unsigned requests, refuse, probe;

static void collect(void) {
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) exit(12);
}

static int prior_slots_valid(void) {
  void **slots = adamas_spec_root_slots();
  for (unsigned i = 0; i < requests; ++i) {
    if (!slots[i] || slots[i] != weak[i]) return 0;
  }
  return 1;
}

void *adamas_spec_allocate(size_t bytes) {
  if (bytes != 16 || requests >= OBJECTS || adamas_spec_root_count() != OBJECTS) exit(15);
  if (!prior_slots_valid()) {
    fprintf(stderr, "invalid prior root before request %u\n", requests + 1);
    exit(8);
  }
  /* The second node is dirty before the third live request in each call.
     Its link is overwritten after that request. Inspect both fields now. */
  if (requests == 3 || requests == 6) {
    void *second = weak[requests - 1];
    if (((const int32_t *)second)[1] != 33 ||
        *(void **)((char *)second + 8) != weak[requests - 2]) {
      fprintf(stderr, "unpublished field before request %u\n", requests + 1);
      exit(13);
    }
  }
  if (requests) collect();
  unsigned index = requests++;
  if (requests == refuse) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  void *object = GC_malloc(bytes);
  if (!object) exit(5);
  weak[index] = object;
  if (GC_general_register_disappearing_link(&weak[index], object) != 0) exit(5);
  return object;
}

static void *run_program(void *status) {
  *(int *)status = adamas_spec_program();
  if (probe != INTACT && requests == OBJECTS) {
    /* Remove every root to the first graph's second and third nodes, then
       optionally break the only edge from its first node. Exit before GC. */
    void **slots = adamas_spec_root_slots();
    for (size_t i = 0; i < adamas_spec_root_count(); ++i) {
      if (slots[i] == weak[2] || slots[i] == weak[3]) slots[i] = NULL;
    }
    if (probe == BREAK_EDGE) *(void **)((char *)weak[1] + 8) = NULL;
  }
  return NULL;
}

int main(int argc, char **argv) {
  if (argc != 3) return 2;
  refuse = (unsigned)strtoul(argv[1], NULL, 10);
  probe = (unsigned)strtoul(argv[2], NULL, 10);
  setvbuf(stdout, NULL, _IONBF, 0);
  GC_init();
  weak = GC_malloc_atomic_uncollectable(OBJECTS * sizeof(*weak));
  if (!weak) return 5;
  for (unsigned i = 0; i < OBJECTS; ++i) weak[i] = NULL;
  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) ||
      GC_pthread_join(worker, NULL) || status || requests != OBJECTS) return 6;

  /* The producer's stack and registers are gone. Weak links are atomic. */
  collect();
  if (adamas_spec_root_count() != OBJECTS || (probe == INTACT && !prior_slots_valid())) return 8;
  if (probe != INTACT && (adamas_spec_root_slots()[2] || adamas_spec_root_slots()[3])) return 11;
  if (probe == BREAK_EDGE) {
    if (!weak[0] || !weak[1] || weak[2] || weak[3]) return 10;
    for (unsigned i = 4; i < OBJECTS; ++i) if (!weak[i]) return 10;
    fputs("lost transitive physical objects 2 3\n", stderr);
    return 7;
  }
  for (unsigned i = 0; i < OBJECTS; ++i) {
    if (!weak[i]) {
      fprintf(stderr, "lost physical object %u\n", i);
      return 7;
    }
    for (unsigned j = 0; j < i; ++j) if (weak[i] == weak[j]) return 8;
  }
  const unsigned targets[] = {0, 2, 3, 1, 5, 6, 4};
  const int32_t values[] = {10, 11, 33, 50, 71, 33, 50};
  for (unsigned i = 0; i < OBJECTS; ++i) {
    const int32_t *header = weak[i];
    const void *const *link = (const void *const *)((const char *)weak[i] + 8);
    if (header[1] != values[i] || *link != weak[targets[i]]) return 9;
  }
  if (probe == LINKS_ONLY) fputs("preserved through links alone 2 3\n", stderr);
  else fprintf(stderr, "partial graph roots preserved %u\n", requests);
  return 0;
}
