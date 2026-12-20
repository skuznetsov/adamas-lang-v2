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

static unsigned requests;
static uintptr_t addresses[7];
static int unchecked;

/* Addresses are complemented so the oracle does not itself retain objects. */
static void check_object(unsigned index, unsigned link_index, int32_t value) {
  const char *object = (const char *)~addresses[index];
  void *link;
  int32_t scalar;
  memcpy(&scalar, object + 4, sizeof(scalar));
  memcpy(&link, object + 8, sizeof(link));
  if (scalar != value || (uintptr_t)link != ~addresses[link_index]) {
    fprintf(stderr, "invalid mixed object %u after request %u\n", index + 1, requests);
    exit(13);
  }
}

static void check_fields(void) {
  if (unchecked) return;
  void **roots = adamas_spec_root_slots();
  for (unsigned i = 0; i < requests; ++i) {
    unsigned slot;
    for (slot = 0; slot < 7; ++slot)
      if ((uintptr_t)roots[slot] == ~addresses[i]) break;
    if (slot == 7) {
      fprintf(stderr, "missing root for request %u\n", i + 1);
      exit(9);
    }
  }
  if (requests >= 1) check_object(0, 0, 10);
  if (requests >= 2) {
    int32_t payload;
    memcpy(&payload, (const char *)~addresses[1] + 4, sizeof(payload));
    if (payload != 37) exit(14);
  }
  if (requests >= 3) check_object(2, 1, 20);
  if (requests >= 4) check_object(3, 3, 9);
  if (requests >= 5) check_object(4, 4, 99);
  if (requests >= 6) check_object(5, 1, 15);
  if (requests >= 7) check_object(6, 1, 99);
}

void *adamas_spec_allocate(size_t bytes) {
  check_fields();
  if (bytes != (requests == 1 ? 8 : 16)) exit(15);
  if (requests) {
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before) exit(12);
  }
  if (requests >= 7) exit(10);
  void *object = GC_malloc(bytes);
  addresses[requests++] = ~(uintptr_t)object;
  return object;
}

int main(int argc, char **argv) {
  if (argc > 2 || (argc == 2 && strcmp(argv[1], "unchecked") != 0)) return 2;
  unchecked = argc == 2;
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_fields();
  return requests == 7 ? status : 11;
}
