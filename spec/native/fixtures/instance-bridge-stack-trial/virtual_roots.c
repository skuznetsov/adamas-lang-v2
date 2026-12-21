#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void GC_init(void);
void *GC_malloc(size_t);
void *GC_malloc_atomic_uncollectable(size_t);
void GC_gcollect(void);
int GC_general_register_disappearing_link(void **, const void *);
int adamas_spec_program(void);
void **adamas_spec_root_slots(void);

static void **links;
static unsigned requests, fail_at, count;
static const int values[] = {7, 13, 11, 23, 17, 37};
static const int virtual_values[] = {7, 11, 23, 37};
static const int *expected;

static void check_roots(void) {
  void **slots = adamas_spec_root_slots();
  for (unsigned i = 0; i < count; ++i) {
    if (i >= requests ? slots[i] != NULL : !slots[i] || slots[i] != links[i]) {
      fprintf(stderr, "invalid root %u after %u requests\n", i, requests);
      exit(7);
    }
    if (i < requests) {
      const int32_t *record = slots[i];
      if (record[0] != 0 || record[1] != expected[i]) {
        fprintf(stderr, "invalid record %u\n", i);
        exit(8);
      }
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  check_roots();
  GC_gcollect();
  check_roots();
  unsigned slot = requests++;
  if (slot >= count || bytes != 2 * sizeof(int32_t)) exit(5);
  if (requests == fail_at) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  void *object = GC_malloc(bytes);
  if (!object) exit(5);
  links[slot] = object;
  if (GC_general_register_disappearing_link(&links[slot], object) != 0) exit(5);
  return object;
}

int main(int argc, char **argv) {
  if (argc != 3) return 2;
  count = strcmp(argv[1], "virtual") == 0 ? 4 : 6;
  expected = count == 4 ? virtual_values : values;
  fail_at = (unsigned)strtoul(argv[2], NULL, 10);
  setvbuf(stdout, NULL, _IONBF, 0);
  GC_init();
  links = GC_malloc_atomic_uncollectable(count * sizeof(*links));
  if (!links) return 5;
  memset(links, 0, count * sizeof(*links));
  int status = adamas_spec_program();
  GC_gcollect();
  check_roots();
  if (requests != count) return 9;
  fprintf(stderr, "heap requests %u\n", requests);
  return status;
}
