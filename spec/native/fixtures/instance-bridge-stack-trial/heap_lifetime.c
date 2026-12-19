#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Probe-only declarations for the manifest-pinned arm64 collector. */
void GC_init(void);
void *GC_malloc(size_t);
void *GC_malloc_atomic_uncollectable(size_t);
void GC_gcollect(void);
uintptr_t GC_get_gc_no(void);
int GC_general_register_disappearing_link(void **, const void *);
int GC_pthread_create(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
int GC_pthread_join(pthread_t, void **);

struct counter {
  int32_t class_id;
  int32_t value;
};

int adamas_spec_program(void);
struct counter **adamas_spec_root_slots(void);

enum { ROOT_SLOT_COUNT = 6, FIRST_LOCAL_SLOT = 1, SECOND_LOCAL_SLOT = 4 };
enum { LOCAL_SLOTS = (1u << FIRST_LOCAL_SLOT) | (1u << SECOND_LOCAL_SLOT) };

static const int32_t expected_values[ROOT_SLOT_COUNT] = {7, 13, 11, 23, 17, 37};
static void **weak_links;
static unsigned program_allocations;
static int release_locals;
static int check_stack_copy;
static int perturb_stack_copy;
static unsigned fail_slot = ROOT_SLOT_COUNT;
static unsigned local_collections;
static unsigned local_receivers;

static int expected_empty(unsigned slot) {
  return release_locals && (slot == FIRST_LOCAL_SLOT || slot == SECOND_LOCAL_SLOT);
}

static void *allocate(size_t bytes, int fail, int collect) {
  unsigned allocated = program_allocations++;
  if (allocated >= ROOT_SLOT_COUNT || bytes != sizeof(struct counter)) {
    fprintf(stderr, "unexpected allocation %u of %zu bytes\n", allocated + 1, bytes);
    exit(5);
  }

  struct counter *volatile *slots = adamas_spec_root_slots();
  for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
    struct counter *root = slots[slot];
    int empty = slot >= allocated || expected_empty(slot);
    if (empty ? root != NULL : !root || root != weak_links[slot]) {
      fprintf(stderr, "invalid root slot %u before allocation %u\n", slot, allocated + 1);
      exit(7);
    }
  }

  if (collect) {
    uintptr_t before = GC_get_gc_no();
    GC_gcollect();
    if (GC_get_gc_no() <= before) {
      fprintf(stderr, "collection did not advance at allocation %u\n", allocated + 1);
      exit(6);
    }
    local_collections |= 1u << allocated;
  }
  if (fail) {
    return NULL;
  }
  void *object = GC_malloc(bytes);
  if (!object) {
    fputs("unexpected null from the collector\n", stderr);
    exit(5);
  }
  weak_links[allocated] = object;
  if (GC_general_register_disappearing_link(&weak_links[allocated], object) != 0) {
    fputs("could not register disappearing link\n", stderr);
    exit(5);
  }
  return object;
}

void *adamas_spec_allocate(size_t bytes) {
  return allocate(bytes, 0, 0);
}

void *adamas_spec_refuse_second_local(size_t bytes) {
  return allocate(bytes, program_allocations == SECOND_LOCAL_SLOT, 0);
}

void *adamas_spec_collect_local(size_t bytes) {
  unsigned slot = program_allocations;
  if (slot != FIRST_LOCAL_SLOT && slot != SECOND_LOCAL_SLOT) {
    fprintf(stderr, "unexpected local allocation at slot %u\n", slot);
    exit(5);
  }
  return allocate(bytes, slot == fail_slot, 1);
}

void adamas_spec_check_local_receiver(struct counter *receiver) {
  unsigned slot = program_allocations - 1;
  if (!check_stack_copy || (slot != FIRST_LOCAL_SLOT && slot != SECOND_LOCAL_SLOT)) {
    return;
  }
  if (!(local_collections & (1u << slot))) {
    fprintf(stderr, "local allocation at slot %u skipped probe collection\n", slot);
    exit(10);
  }

  pthread_t thread = pthread_self();
  uintptr_t top = (uintptr_t)pthread_get_stackaddr_np(thread);
  uintptr_t address = (uintptr_t)receiver;
  if (address >= top || top - address > pthread_get_stacksize_np(thread) ||
      top - address < sizeof(*receiver)) {
    fprintf(stderr, "local receiver for slot %u is outside the worker stack\n", slot);
    exit(11);
  }
  const struct counter *root = adamas_spec_root_slots()[slot];
  if (!root || root != weak_links[slot] || root->class_id != 0 ||
      root->value != expected_values[slot] || receiver->class_id != root->class_id ||
      receiver->value != root->value) {
    fprintf(stderr, "local record at slot %u differs from its rooted copy\n", slot);
    exit(12);
  }
  local_receivers |= 1u << slot;
  /* Change only the observed stack copy, after checking its original bytes.
     The leaf's result must reflect this change if it reads from that copy. */
  if (perturb_stack_copy) {
    receiver->value += 100;
  }
}

/* Used only by the test's field-read mutant. */
struct counter *adamas_spec_local_heap(struct counter *receiver) {
  unsigned slot = program_allocations - 1;
  if (slot != FIRST_LOCAL_SLOT && slot != SECOND_LOCAL_SLOT) {
    return receiver;
  }
  return adamas_spec_root_slots()[slot];
}

static void *run_program(void *opaque) {
  int *status = opaque;
  *status = adamas_spec_program();
  return NULL;
}

int main(int argc, char **argv) {
  if (argc >= 2 && strcmp(argv[1], "stack-copy") == 0) {
    check_stack_copy = 1;
    if (argc == 3 && strcmp(argv[2], "fail-first") == 0) {
      fail_slot = FIRST_LOCAL_SLOT;
    } else if (argc == 3 && strcmp(argv[2], "fail-second") == 0) {
      fail_slot = SECOND_LOCAL_SLOT;
    } else if (argc == 3 && strcmp(argv[2], "perturb") == 0) {
      perturb_stack_copy = 1;
    } else if (argc != 2) {
      fputs("expected stack-copy with optional fail-first, fail-second, or perturb\n", stderr);
      return 3;
    }
  } else if (argc != 1 && (argc != 2 || strcmp(argv[1], "retained") != 0)) {
    fputs("expected retained, stack-copy, or no arguments\n", stderr);
    return 3;
  }
  release_locals = argc == 1;
  setvbuf(stdout, NULL, _IONBF, 0);
  GC_init();
  /* Atomic storage keeps the disappearing links from becoming strong roots. */
  weak_links = GC_malloc_atomic_uncollectable(sizeof(*weak_links) * ROOT_SLOT_COUNT);
  if (!weak_links) {
    fputs("could not allocate disappearing link storage\n", stderr);
    return 3;
  }
  memset(weak_links, 0, sizeof(*weak_links) * ROOT_SLOT_COUNT);

  pthread_t worker;
  int status = -1;
  if (GC_pthread_create(&worker, NULL, run_program, &status) != 0 ||
      GC_pthread_join(worker, NULL) != 0 || status != 0) {
    fputs("GC-managed program thread failed\n", stderr);
    return 4;
  }
  if (program_allocations != ROOT_SLOT_COUNT) {
    fprintf(stderr, "expected %u allocations, got %u\n", (unsigned)ROOT_SLOT_COUNT, program_allocations);
    return 5;
  }
  if (check_stack_copy && local_receivers != LOCAL_SLOTS) {
    fputs("expected both local leaf receivers\n", stderr);
    return 11;
  }

  /* The main thread must avoid reading roots or weak links before GC. */
  uintptr_t before = GC_get_gc_no();
  GC_gcollect();
  if (GC_get_gc_no() <= before) {
    fputs("forced collection did not advance GC counter\n", stderr);
    return 6;
  }

  struct counter *volatile *slots = adamas_spec_root_slots();
  for (unsigned slot = 0; slot < ROOT_SLOT_COUNT; ++slot) {
    if (expected_empty(slot)) {
      if (weak_links[slot]) {
        fprintf(stderr, "released object in slot %u survived collection\n", slot);
        return 9;
      }
      if (!slots[slot]) {
        continue;
      }
    } else {
      struct counter *root = slots[slot];
      if (root && root == weak_links[slot] && root->value == expected_values[slot]) {
        continue;
      }
    }
    fprintf(stderr, "invalid root slot %u after collection\n", slot);
    return 8;
  }
  return 0;
}
