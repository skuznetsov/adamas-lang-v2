#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
long adamas_spec_root_count(void);
void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);

/* How many objects of main and of the active callers exist before each
   request. A callee's objects replace those of an earlier sibling. */
static const unsigned live_before[] = {
  0, 1,                   /* main: node, leaf */
  2, 3, 4, 5, 6, 7,       /* deep, work, pair */
  4, 5, 6, 7,             /* deep's second work, pair */
  2, 3, 4, 3,             /* siblings, pair, one */
  2, 3, 4, 5, 6,          /* chain, work, pair */
  2, 3,                   /* last, one */
  2, 3,                   /* pair from main */
};
#define REQUESTS (sizeof(live_before) / sizeof(*live_before))

static uintptr_t live[8]; /* Complements, so they are not roots. */
static unsigned requests;

static void check_roots(unsigned count) {
  void **roots = adamas_spec_root_slots();
  long size = adamas_spec_root_count();
  for (unsigned i = 0; i < count; ++i) {
    int found = 0;
    for (long slot = 0; slot < size; ++slot)
      if ((uintptr_t)roots[slot] == ~live[i]) found = 1;
    if (!found) {
      fprintf(stderr, "missing root %u at request %u\n", i, requests);
      exit(9);
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  if (requests >= REQUESTS) exit(15);
  unsigned count = live_before[requests];
  check_roots(count);
  uintptr_t before = GC_get_gc_no();
  if (requests) {
    GC_gcollect();
    if (GC_get_gc_no() <= before) exit(12);
  }
  void *object = GC_malloc(bytes);
  for (unsigned i = 0; i < count; ++i)
    if ((uintptr_t)object == ~live[i]) exit(13);
  live[count] = ~(uintptr_t)object;
  ++requests;
  return object;
}

int main(void) {
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  return requests == REQUESTS ? status : 11;
}
