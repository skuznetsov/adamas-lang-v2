#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

/* Probe-only declarations for the manifest-pinned arm64 collector. */
void GC_init(void);
void *GC_malloc(size_t);
uintptr_t GC_get_gc_no(void);
size_t GC_get_heap_size(void);
void GC_set_max_heap_size(uintptr_t);
void GC_set_max_retries(uintptr_t);
void GC_set_warn_proc(void (*)(char *, uintptr_t));
void GC_ignore_warn_proc(char *, uintptr_t);

struct instance {
  int32_t class_id;
  int32_t value;
};

_Static_assert(sizeof(struct instance) == 8, "the native instance must occupy eight bytes");

enum { HEAP_LIMIT = 2 * 1024 * 1024 };

/* Retain each allocation in the collector's static root range. */
static struct instance *volatile live_instances[HEAP_LIMIT / sizeof(struct instance)];

int main(void) {
  GC_set_max_heap_size(HEAP_LIMIT);
  GC_set_max_retries(0);
  GC_set_warn_proc(GC_ignore_warn_proc);
  GC_init();

  bool collected_on_success = false;
  for (size_t slot = 0; slot < sizeof(live_instances) / sizeof(live_instances[0]); ++slot) {
    /* The probe calls the collector only from this thread. */
    uintptr_t before = GC_get_gc_no();
    struct instance *object = GC_malloc(sizeof(*object));
    bool collected = GC_get_gc_no() > before;
    if (GC_get_heap_size() > HEAP_LIMIT) {
      fputs("collector exceeded the test heap limit\n", stderr);
      return 1;
    }
    if (!object) {
      if (!collected_on_success) {
        fputs("no successful instance allocation entered collection\n", stderr);
        return 2;
      }
      puts("instance allocation entered collection and succeeded");
      puts("instance allocation returned null with a capped heap");
      return 0;
    }
    live_instances[slot] = object;
    collected_on_success |= collected;
  }

  fputs("default allocation failure did not return null within the probe budget\n", stderr);
  return 3;
}
