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

static uintptr_t addresses[12];
static unsigned requests;
static unsigned refuse;
static int overflow_input;

static void check_object(unsigned index, int32_t value, int link_index) {
  uintptr_t address = ~addresses[index];
  int found = 0;
  void **roots = adamas_spec_root_slots();
  for (unsigned i = 0; i < 12; ++i)
    if ((uintptr_t)roots[i] == address) found = 1;
  if (!found) {
    fprintf(stderr, "missing root %u after request %u\n", index, requests);
    exit(9);
  }
  int32_t actual;
  memcpy(&actual, (const char *)address + 4, sizeof(actual));
  if (actual != value) {
    fprintf(stderr, "wrong scalar %u after request %u: %d != %d\n", index, requests, actual, value);
    exit(13);
  }
  if (link_index >= 0) {
    uintptr_t link;
    memcpy(&link, (const char *)address + 8, sizeof(link));
    if (link != ~addresses[link_index]) {
      fprintf(stderr, "wrong link %u after request %u\n", index, requests);
      exit(14);
    }
  }
}

static void check_fields(void) {
  if (requests >= 1) check_object(0, 10, 0);
  if (requests >= 2) check_object(1, overflow_input ? INT32_MAX - 1 : 37, -1);
  if (requests >= 3) check_object(2, 71, -1);
  if (requests >= 4) check_object(3, 20, 1);
  if (requests >= 5) check_object(4, requests == 5 ? 9 : 12, 4);
  if (requests >= 6) check_object(5, 99, 5);
  if (requests >= 7) check_object(6, requests == 7 ? -10 : -13, 6);
  if (requests >= 8) check_object(7, 99, 7);
  if (requests >= 9) check_object(8, 15, 1);
  if (requests >= 10) check_object(9, 102, 1);
  if (requests >= 11) check_object(10, 31, 2);
  if (requests >= 12) check_object(11, 102, 2);
}

void *adamas_spec_allocate(size_t bytes) {
  check_fields();
  if (requests >= 12 || bytes != ((requests == 1 || requests == 2) ? 8 : 16)) exit(15);
  if (requests) {
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before) exit(12);
  }
  if (++requests == refuse) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  void *object = GC_malloc(bytes);
  addresses[requests - 1] = ~(uintptr_t)object;
  return object;
}

int main(int argc, char **argv) {
  if (argc != 2 && argc != 3) return 2;
  overflow_input = argc == 3;
  refuse = (unsigned)strtoul(argv[1], NULL, 10);
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_fields();
  return requests == 12 ? status : 11;
}
