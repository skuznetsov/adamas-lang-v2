#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);

/* Observe publication order, independent of conservative GC reachability. */
static uintptr_t *expected;
static unsigned requests, fail_at, request_count;

static void check_roots(void) {
  void **roots = adamas_spec_root_slots();
  for (unsigned i = 0; i < requests; ++i) {
    if ((uintptr_t)roots[i] != ~expected[i]) {
      fprintf(stderr, "invalid root %u after request %u\n", i, requests);
      exit(9);
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  check_roots();
  if (requests) {
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before)
      exit(12);
  }
  if (requests == request_count)
    exit(10);
  if (++requests == fail_at) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  void *object = GC_malloc(bytes);
  /* The address oracle must not itself keep the allocation alive. */
  expected[requests - 1] = ~(uintptr_t)object;
  return object;
}

int main(int argc, char **argv) {
  if (argc != 3)
    return 2;
  fail_at = (unsigned)strtoul(argv[1], NULL, 10);
  request_count = (unsigned)strtoul(argv[2], NULL, 10);
  expected = calloc(request_count, sizeof(*expected));
  if (!request_count || !expected)
    return 3;
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_roots();
  free(expected);
  return requests == request_count ? status : 11;
}
