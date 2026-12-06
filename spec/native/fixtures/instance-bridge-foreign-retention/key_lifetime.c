#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

_Static_assert(sizeof(pthread_key_t) == sizeof(uint64_t), "unexpected TLS key ABI");

enum {
  ADAMAS_SPEC_KEY_NOT_CONSUMED = 70,
  ADAMAS_SPEC_KEY_NOT_CREATED = 71,
  ADAMAS_SPEC_KEY_MISUSE = 72,
  ADAMAS_SPEC_ATEXIT_REGISTRATION_FAILED = 73,
};

static pthread_key_t owned_key;
static int owned_key_created;
static int owned_key_consumed;

static void adamas_spec_fail(int status, const char *message) {
  (void)fflush(stdout);
  (void)fputs(message, stderr);
  (void)fflush(stderr);
  _Exit(status);
}

static void adamas_spec_check_key_consumed(void) {
  if (!owned_key_created) {
    adamas_spec_fail(ADAMAS_SPEC_KEY_NOT_CREATED,
                     "owned TLS key was not created\n");
  }
  if (!owned_key_consumed) {
    adamas_spec_fail(ADAMAS_SPEC_KEY_NOT_CONSUMED,
                     "owned TLS key was not consumed\n");
  }
}

/* Register before main so a missing call to adamas_spec_key_create cannot pass. */
__attribute__((constructor)) static void adamas_spec_initialize(void) {
  if (atexit(adamas_spec_check_key_consumed) != 0) {
    adamas_spec_fail(ADAMAS_SPEC_ATEXIT_REGISTRATION_FAILED,
                     "could not register owned TLS key check\n");
  }
}

int adamas_spec_key_create(pthread_key_t *key,
                           void (*destructor)(void *)) {
  if (key == NULL || owned_key_created) {
    adamas_spec_fail(ADAMAS_SPEC_KEY_MISUSE,
                     "untracked or duplicate TLS key operation\n");
  }

  const int status = pthread_key_create(key, destructor);
  if (status == 0) {
    owned_key = *key;
    owned_key_created = 1;
  }
  return status;
}

int adamas_spec_key_delete(pthread_key_t key) {
  if (!owned_key_created || owned_key_consumed || key != owned_key) {
    adamas_spec_fail(ADAMAS_SPEC_KEY_MISUSE,
                     "untracked or duplicate TLS key operation\n");
  }

  const int status = pthread_key_delete(key);
  if (status == 0) {
    owned_key_consumed = 1;
  }
  return status;
}
