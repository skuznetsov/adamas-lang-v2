#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

void *GC_malloc(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);
void **adamas_spec_root_slots(void);

/* Encoded addresses do not themselves retain the collected objects. */
static uintptr_t objects[64];
static size_t object_count;

void *adamas_spec_allocate(size_t bytes) {
  if (object_count == sizeof(objects) / sizeof(objects[0])) exit(2);
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() == before) {
    fputs("collection did not run\n", stderr);
    exit(12);
  }
  void *object = GC_malloc(bytes);
  if (!object) exit(5);
  objects[object_count] = ~(uintptr_t)object;
  fprintf(stderr, "A %zu\n", object_count++);
  return object;
}

void adamas_spec_root_event(int phase, void **slot, void *value) {
  uintptr_t offset = (uintptr_t)slot - (uintptr_t)adamas_spec_root_slots();
  int object = -1;
  for (size_t i = 0; i < object_count; ++i) {
    if (objects[i] == ~(uintptr_t)value) {
      object = (int)i;
      break;
    }
  }
  fprintf(stderr, "%c %zu %d\n", phase, (size_t)(offset / sizeof(void *)), object);
}
