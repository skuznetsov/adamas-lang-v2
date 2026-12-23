#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct allocation {
  void *address;
  int live;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct allocation allocations[64];
static int allocation_count;
static int joined_count;
static size_t prefix_size;
static int published = -1;
static int borrowed = -1;

static void fail(const char *message) {
  fprintf(stderr, "arc observer: %s\n", message);
  fflush(stderr);
  _Exit(42);
}

static int live_index(void *address) {
  for (int i = allocation_count - 1; i >= 0; --i) {
    if (allocations[i].live && allocations[i].address == address) return i;
  }
  return -1;
}

static int object_index(void *object) {
  for (int i = allocation_count - 1; i >= 0; --i) {
    if (allocations[i].live &&
        (char *)allocations[i].address + prefix_size == object) return i;
  }
  return -1;
}

void adamas_spec_begin(int prefix) {
  if (prefix != 0 && prefix != 8) fail("unexpected prefix");
  prefix_size = (size_t)prefix;
}

void *adamas_spec_malloc(size_t size) {
  void *address = malloc(size);
  if (!address) fail("malloc failed");
  pthread_mutex_lock(&lock);
  if (allocation_count == 64) fail("allocation table exhausted");
  allocations[allocation_count++] = (struct allocation){address, 1};
  pthread_mutex_unlock(&lock);
  return address;
}

void *adamas_spec_fail_malloc(size_t size) {
  (void)size;
  return NULL;
}

void adamas_spec_free(void *address) {
  if (!address) fail("unexpected null free");
  pthread_mutex_lock(&lock);
  int index = live_index(address);
  if (index < 0) fail("unknown or duplicate free");
  allocations[index].live = 0;
  pthread_mutex_unlock(&lock);
  free(address);
}

void adamas_spec_borrow(void *object) {
  pthread_mutex_lock(&lock);
  if (object_index(object) < 0) fail("borrow after release");
  pthread_mutex_unlock(&lock);
}

/* Keep the allocation generation, so an address reused before join
   cannot make a dead borrow look live. */
void adamas_spec_expect_borrow(void *object) {
  pthread_mutex_lock(&lock);
  borrowed = object_index(object);
  if (borrowed < 0) fail("expected a live child");
  pthread_mutex_unlock(&lock);
}

/* The early-drop control ends ownership without invalidating the C pointer.
   It must fail at the next method entry before any field load. */
void adamas_spec_quarantine(void *base) {
  pthread_mutex_lock(&lock);
  int index = live_index(base);
  if (index < 0) fail("invalid early release");
  allocations[index].live = 0;
  pthread_mutex_unlock(&lock);
}

int adamas_spec_pthread_create(pthread_t *thread, const pthread_attr_t *attributes,
                               void *(*entry)(void *), void *context) {
  /* The first context field is the receiver pointer. */
  pthread_mutex_lock(&lock);
  void *receiver;
  memcpy(&receiver, context, sizeof(receiver));
  published = object_index(receiver);
  if (published < 0) fail("receiver dead at publication");
  if (borrowed >= 0 && !allocations[borrowed].live) fail("borrowed child dead at publication");
  pthread_mutex_unlock(&lock);
  return pthread_create(thread, attributes, entry, context);
}

int adamas_spec_pthread_join(pthread_t thread, void **result) {
  pthread_mutex_lock(&lock);
  if (published < 0 || !allocations[published].live) fail("receiver dead before join");
  if (borrowed >= 0 && !allocations[borrowed].live) fail("borrowed child dead before join");
  pthread_mutex_unlock(&lock);
  int status = pthread_join(thread, result);
  pthread_mutex_lock(&lock);
  if (!allocations[published].live) fail("receiver dead during join");
  if (borrowed >= 0 && !allocations[borrowed].live) fail("borrowed child dead during join");
  if (status == 0) ++joined_count;
  pthread_mutex_unlock(&lock);
  return status;
}

void adamas_spec_finish(int expected_allocations, int expected_joins) {
  pthread_mutex_lock(&lock);
  if (allocation_count != expected_allocations) fail("allocation count mismatch");
  if (joined_count != expected_joins) fail("join count mismatch");
  for (int i = 0; i < allocation_count; ++i) {
    if (allocations[i].live) fail("allocation still live at exit");
  }
  pthread_mutex_unlock(&lock);
}

int adamas_spec_refuse_create(pthread_t *thread, const pthread_attr_t *attributes,
                              void *(*entry)(void *), void *context) {
  (void)thread;
  (void)attributes;
  (void)entry;
  (void)context;
  return EAGAIN;
}

int adamas_spec_refuse_join(pthread_t thread, void **result) {
  /* Reap the real worker before reporting failure to the generated caller. */
  int status = adamas_spec_pthread_join(thread, result);
  return status == 0 ? EINVAL : status;
}
