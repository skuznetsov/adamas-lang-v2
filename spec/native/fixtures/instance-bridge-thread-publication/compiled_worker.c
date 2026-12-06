#define _DARWIN_C_SOURCE
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

int GC_pthread_create(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
int GC_pthread_join(pthread_t, void **);

void adamas_spec_check_worker(void) {
    if (pthread_main_np()) {
        fputs("joined worker ran on the main thread\n", stderr);
        _Exit(23);
    }
}

int adamas_spec_sync_create(pthread_t *handle, const pthread_attr_t *attributes,
                           void *(*start)(void *), void *context) {
    (void)attributes;
    *handle = pthread_self();
    start(context);
    return 0;
}

int adamas_spec_sync_join(pthread_t handle, void **result) {
    (void)handle;
    (void)result;
    return 0;
}

static void *(*deferred_worker)(void *);
static void *deferred_context;

int adamas_spec_defer_create(pthread_t *handle, const pthread_attr_t *attributes,
                            void *(*start)(void *), void *context) {
    (void)attributes;
    *handle = pthread_self();
    deferred_worker = start;
    deferred_context = context;
    return 0;
}

int adamas_spec_defer_join(pthread_t handle, void **result) {
    (void)handle;
    pthread_t worker;
    int status = GC_pthread_create(&worker, NULL, deferred_worker, deferred_context);
    return status == 0 ? GC_pthread_join(worker, result) : status;
}

int adamas_spec_refuse_create(pthread_t *handle, const pthread_attr_t *attributes,
                             void *(*start)(void *), void *context) {
    (void)handle;
    (void)attributes;
    (void)start;
    (void)context;
    return EAGAIN;
}

int adamas_spec_refuse_join(pthread_t handle, void **result) {
    (void)handle;
    (void)result;
    return EINVAL;
}
