#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Replace the collector with an exact one. Before each allocation, mark from
   the root table alone and overwrite every object that it does not reach. A
   lost root then changes the output, and no stale stack word can hide it. */
enum { LIMIT = 256 };

void **adamas_spec_root_slots(void);
size_t adamas_spec_root_count(void);

static struct {
  void **words;
  size_t count;
  int marked, dead;
} objects[LIMIT];
static size_t allocated, discarded;

static void mark(void *address) {
  for (size_t i = 0; address && i < allocated; ++i) {
    if (objects[i].words != address) continue;
    if (objects[i].dead) {
      fprintf(stderr, "object %zu is dead but still linked\n", i);
      exit(21);
    }
    if (objects[i].marked) return;
    objects[i].marked = 1;
    for (size_t word = 0; word < objects[i].count; ++word) mark(objects[i].words[word]);
    return;
  }
}

static void collect(void) {
  void **slots = adamas_spec_root_slots();
  size_t roots = adamas_spec_root_count();
  for (size_t i = 0; i < allocated; ++i) objects[i].marked = 0;
  for (size_t slot = 0; slot < roots; ++slot) mark(slots[slot]);
  for (size_t i = 0; i < allocated; ++i) {
    if (objects[i].marked || objects[i].dead) continue;
    memset(objects[i].words, 0x5a, objects[i].count * sizeof(void *));
    objects[i].dead = 1;
    ++discarded;
  }
}

void *adamas_spec_allocate(size_t bytes) {
  collect();
  if (allocated == LIMIT) exit(16);
  size_t count = (bytes + sizeof(void *) - 1) / sizeof(void *);
  void **words = calloc(count, sizeof(void *));
  if (!words) exit(17);
  objects[allocated].words = words;
  objects[allocated++].count = count;
  return words;
}

__attribute__((destructor)) static void report(void) {
  fprintf(stderr, "discarded %zu of %zu\n", discarded, allocated);
}
