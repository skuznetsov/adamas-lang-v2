#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int adamas_spec_program(void);
void **adamas_spec_root_slots(void);
uintptr_t adamas_spec_root_count(void);
void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);

// Keep the observer's static data from rooting the objects it checks.
static uintptr_t objects[6];
static unsigned count;
static unsigned barriers;
static int started;

static void check_roots(void) {
  void **roots = adamas_spec_root_slots();
  uintptr_t slots = adamas_spec_root_count();
  for (unsigned object = 0; object < 6; ++object) {
    uintptr_t i = 0;
    while (i < slots && (uintptr_t)roots[i] != ~objects[object]) ++i;
    if (i == slots) {
      fprintf(stderr, "missing root for object %u at barrier %u\n", object, barriers);
      exit(24);
    }
  }
}

void *adamas_spec_allocate(size_t bytes) {
  if (bytes != 16) exit(20);
  if (!started) {
    started = 1;
    return GC_malloc(bytes);
  }
  if (count == 6) {
    check_roots();
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before) exit(21);
    check_roots();
    int32_t input;
    uintptr_t link;
    memcpy(&input, (void *)(~objects[0] + 4), sizeof(input));
    if (input != 10 + (int32_t)barriers) exit(25);
    memcpy(&link, (void *)(~objects[1] + 8), sizeof(link));
    uintptr_t expected = ~objects[input > 10 ? 2 : 5];
    if (link != expected) {
      fprintf(stderr, "wrong physical hub link for input %d\n", input);
      exit(22);
    }
    count = 0;
    ++barriers;
    return GC_malloc(bytes);
  }
  void *object = GC_malloc(bytes);
  objects[count++] = ~(uintptr_t)object;
  return object;
}

int main(void) {
  int status = adamas_spec_program();
  return barriers == 3 ? status : 23;
}
