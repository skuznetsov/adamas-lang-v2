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

static uintptr_t addresses[5];
static unsigned requests;
static unsigned refuse;
static int large_input;
static int32_t input = 10;
static int same_child;
static int update_holder;

static void check_object(unsigned index, int32_t value, unsigned link_index) {
  uintptr_t address = ~addresses[index];
  int found = 0;
  void **roots = adamas_spec_root_slots();
  for (unsigned i = 0; i < 5; ++i)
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
  if (requests >= 1) check_object(0, 10, 0);
  if (requests >= 2) {
    unsigned selected = requests >= 4 ? (same_child || input > 0 ? 2 : 3) : 1;
    check_object(1, input + (update_holder && requests >= 4), selected);
  }
  if (requests >= 3)
    check_object(2, large_input ? INT32_MAX - (requests >= 4 ? 0 : 3) : requests >= 4 ? 23 : 20, 2);
  if (requests >= 4) check_object(3, 34, 3);
  if (requests >= 5) check_object(4, 99, 4);
}

void *adamas_spec_allocate(size_t bytes) {
  check_fields();
  if (requests >= 5 || bytes != 16) exit(15);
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
  if (argc != 2 && argc != 3) return 2;
  if (argc == 3) {
    large_input = strstr(argv[2], "large") != NULL;
    if (strstr(argv[2], "negative")) input = -10;
    if (strcmp(argv[2], "zero") == 0) input = 0;
    same_child = strstr(argv[2], "same") != NULL;
    update_holder = strcmp(argv[2], "updated-holder") == 0;
  }
  refuse = (unsigned)strtoul(argv[1], NULL, 10);
  setvbuf(stdout, NULL, _IONBF, 0);
  int status = adamas_spec_program();
  check_fields();
  return requests == 5 ? status : 11;
}
