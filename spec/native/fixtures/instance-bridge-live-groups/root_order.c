#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
void *GC_malloc(size_t);

/* Observe publication order, independent of conservative GC reachability. */
enum { request_count = 6 };
static void *expected[request_count];
static unsigned requests, fail_at;

static void check_roots(void) {
  void **roots = adamas_spec_root_slots();
  for (unsigned i = 0; i < requests; ++i) {
    if (roots[i] != expected[i]) {
      fprintf(stderr, "invalid root %u after request %u\n", i, requests);
      exit(9);
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  check_roots();
  if (requests == request_count)
    exit(10);
  if (++requests == fail_at) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  return expected[requests - 1] = GC_malloc(bytes);
}

int main(int argc, char **argv) {
  if (argc != 2)
    return 2;
  fail_at = (unsigned)strtoul(argv[1], NULL, 10);
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_roots();
  return requests == request_count ? status : 11;
}
