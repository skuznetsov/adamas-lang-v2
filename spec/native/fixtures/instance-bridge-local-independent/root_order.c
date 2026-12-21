#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
int adamas_spec_root_count(void);
void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);

/* Complemented addresses do not themselves retain objects during collection. */
static uintptr_t addresses[29];
static unsigned requests, refuse;
static int single_case = -1;
static int large_input;

static void check_object(unsigned index, int32_t value, unsigned link_index) {
  uintptr_t address = ~addresses[index];
  int found = 0;
  void **roots = adamas_spec_root_slots();
  if (index < (unsigned)adamas_spec_root_count() && (uintptr_t)roots[index] == address)
    found = 1;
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
  if (!requests) return;
  check_object(0, 10, 0);
  if (requests == 1) return;
  unsigned groups = (requests - 2) / 7 + 1;
  for (unsigned group = 0; group < groups; ++group) {
    unsigned base = 1 + group * 7;
    unsigned stage = requests - base;
    if (stage > 7) stage = 7;
    unsigned choice = single_case >= 0 ? (unsigned)single_case : group;
    int published = stage >= 6;
    if (stage >= 1) check_object(base, 10, base + (published ? (choice < 2 ? 4 : 5) : 0));
    if (stage >= 2) check_object(base + 1, large_input ? INT32_MAX - (published ? 0 : 3) : (published ? 23 : 20), base + 1);
    if (stage >= 3) check_object(base + 2, published ? 34 : 30, base + 2);
    if (stage >= 4) check_object(base + 3, published ? 45 : 40, base + 3);
    if (stage >= 5) check_object(base + 4, 50, base + (published ? (choice == 0 ? 1 : 2) : 4));
    if (stage >= 6) check_object(base + 5, 60, base + (published ? (choice == 0 || choice == 2 ? 2 : 3) : 5));
    if (stage >= 7) check_object(base + 6, 99, base + 6);
  }
}

void *adamas_spec_allocate(size_t bytes) {
  check_fields();
  unsigned total = single_case >= 0 ? 8 : 29;
  if (requests >= total || bytes != 16) exit(15);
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
  unsigned index = requests - 1;
  addresses[index] = ~(uintptr_t)object;
  return object;
}

int main(int argc, char **argv) {
  if (argc != 2 && argc != 4) return 2;
  refuse = (unsigned)strtoul(argv[1], NULL, 10);
  if (argc == 4) {
    single_case = atoi(argv[2]);
    large_input = atoi(argv[3]);
  }
  if (adamas_spec_root_count() != (single_case >= 0 ? 8 : 29)) return 16;
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_fields();
  return requests == (single_case >= 0 ? 8u : 29u) ? status : 11;
}
