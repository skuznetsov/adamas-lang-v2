#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);

static uintptr_t addresses[7];
static unsigned requests, refuse;
static int32_t input = 10;
static int large_input;

static void check_object(unsigned index, int32_t value, unsigned link_index) {
  uintptr_t address = ~addresses[index];
  int found = 0;
  void **roots = adamas_spec_root_slots();
  for (unsigned i = 0; i < 7; ++i)
    if ((uintptr_t)roots[i] == address) found = 1;
  if (!found) {
    fprintf(stderr, "missing root %u after request %u\n", index, requests);
    exit(9);
  }
  int32_t actual;
  uintptr_t link;
  memcpy(&actual, (const char *)address + 4, sizeof(actual));
  memcpy(&link, (const char *)address + 8, sizeof(link));
  if (actual != value || link != ~addresses[link_index]) {
    fprintf(stderr, "wrong object %u after request %u: value %d expected %d, link %u\n",
            index, requests, actual, value, link_index);
    exit(13);
  }
}

static void check_fields(void) {
  const int published = requests >= 6;
  const int high = input > 20 || (input > 0 && input <= 10);
  if (requests >= 1) check_object(0, 10, 0);
  if (requests >= 2) check_object(1, input, published ? (high ? 3 : 4) : 1);
  if (requests >= 3) {
    int32_t initial = large_input ? INT32_MAX - 3 : 20;
    check_object(2, initial + (published ? 3 : 0), 2);
  }
  if (requests >= 4) check_object(3, 30, published ? (high ? 2 : 5) : 3);
  if (requests >= 5) check_object(4, 40, published ? (input > 20 ? 2 : 5) : 4);
  if (requests >= 6) check_object(5, 54, 5);
  if (requests >= 7) check_object(6, 99, 6);
}

void *adamas_spec_allocate(size_t bytes) {
  check_fields();
  if (requests >= 7 || bytes != 16) exit(15);
  if (requests) {
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before) exit(12);
    check_fields();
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
  if (argc != 3 && argc != 4) return 2;
  refuse = (unsigned)strtoul(argv[1], NULL, 10);
  input = (int32_t)strtol(argv[2], NULL, 10);
  large_input = argc == 4;
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_fields();
  return requests == 7 ? status : 11;
}
