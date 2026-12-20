#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);

/* Observe publication order, independent of conservative GC reachability. */
static uintptr_t *expected;
static unsigned requests, fail_at, request_count;
static int observe_live_fields;

/* This opt-in probe is specific to the two-Int32 live-groups fixture. */
static void check_field(unsigned slot, int32_t expected_value) {
  void **roots = adamas_spec_root_slots();
  int32_t value;
  memcpy(&value, (const char *)roots[slot] + sizeof(int32_t), sizeof(value));
  if (value != expected_value) {
    fprintf(stderr, "invalid field %u after request %u: %d != %d\n",
            slot, requests, value, expected_value);
    exit(13);
  }
  memcpy(&value, (const char *)roots[slot] + 2 * sizeof(int32_t), sizeof(value));
  if (value != 40) {
    fprintf(stderr, "invalid other field %u after request %u: %d\n", slot, requests, value);
    exit(14);
  }
}

static void check_live_fields(void) {
  if (!observe_live_fields)
    return;
  if (requests >= 1) check_field(0, 7);
  if (requests >= 2) check_field(1, requests == 2 ? 10 : 14);
  if (requests >= 3) check_field(2, 22);
  if (requests >= 4) check_field(3, requests == 4 ? -11 : -7);
  if (requests >= 5) check_field(4, 11);
  if (requests >= 6) check_field(5, 20);
}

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
  check_live_fields();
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
  if (argc != 3 && argc != 4)
    return 2;
  if (argc == 4 && strcmp(argv[3], "live-fields") != 0)
    return 2;
  observe_live_fields = argc == 4;
  fail_at = (unsigned)strtoul(argv[1], NULL, 10);
  request_count = (unsigned)strtoul(argv[2], NULL, 10);
  expected = calloc(request_count, sizeof(*expected));
  if (!request_count || !expected)
    return 3;
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_roots();
  check_live_fields();
  free(expected);
  return requests == request_count ? status : 11;
}
