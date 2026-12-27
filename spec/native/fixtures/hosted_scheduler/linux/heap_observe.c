/* Link with --wrap for each listed function. These counters observe calls
 * through link-visible allocator symbols in the client and generated object.
 * Hidden libc entry points and direct mappings are outside this observer.
 * The generated object's undefined symbols are checked separately.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static uint64_t allocations, releases, host_calls;
uint64_t heap_observed_allocations(void) { return allocations; }
uint64_t heap_observed_releases(void) { return releases; }
uint64_t heap_observed_host_calls(void) { return host_calls; }

void *__real_malloc(size_t);
void *__real_calloc(size_t, size_t);
void *__real_realloc(void *, size_t);
void __real_free(void *);
void *__real_aligned_alloc(size_t, size_t);
int __real_posix_memalign(void **, size_t, size_t);
ssize_t __real_read(int, void *, size_t);
ssize_t __real_write(int, const void *, size_t);
int __real_close(int);
int __real_poll(struct pollfd *, nfds_t, int);
int __real_ppoll(struct pollfd *, nfds_t, const struct timespec *, const sigset_t *);
int __real_fcntl(int, int, ...);
int __real_clock_gettime(clockid_t, struct timespec *);

void *__wrap_malloc(size_t n) { ++allocations; return __real_malloc(n); }
void *__wrap_calloc(size_t n, size_t size) { ++allocations; return __real_calloc(n, size); }
void *__wrap_realloc(void *p, size_t n) { ++allocations; return __real_realloc(p, n); }
void __wrap_free(void *p) { ++releases; __real_free(p); }
void *__wrap_aligned_alloc(size_t a, size_t n) { ++allocations; return __real_aligned_alloc(a, n); }
int __wrap_posix_memalign(void **p, size_t a, size_t n)
{
    ++allocations;
    return __real_posix_memalign(p, a, n);
}

ssize_t __wrap_read(int fd, void *p, size_t n) { ++host_calls; return __real_read(fd, p, n); }
ssize_t __wrap_write(int fd, const void *p, size_t n) { ++host_calls; return __real_write(fd, p, n); }
int __wrap_close(int fd) { ++host_calls; return __real_close(fd); }
int __wrap_poll(struct pollfd *p, nfds_t n, int ms) { ++host_calls; return __real_poll(p, n, ms); }
int __wrap_ppoll(struct pollfd *p, nfds_t n, const struct timespec *t, const sigset_t *mask)
{
    ++host_calls;
    return __real_ppoll(p, n, t, mask);
}
int __wrap_fcntl(int fd, int command, ...)
{
    ++host_calls;
    /* The client uses these commands only. Fail closed for an unexpected
     * command rather than forwarding an incorrectly typed variadic value. */
    if (command == F_GETFL || command == F_GETFD)
        return __real_fcntl(fd, command);
    if (command == F_SETFL || command == F_SETFD) {
        va_list args;
        va_start(args, command);
        int value = va_arg(args, int);
        va_end(args);
        return __real_fcntl(fd, command, value);
    }
    _exit(92);
}
int __wrap_clock_gettime(clockid_t clock, struct timespec *t)
{
    ++host_calls;
    /* A substituted clock is deliberately observable as an allocation. */
    void *p = __wrap_malloc(17);
    __wrap_free(p);
    return __real_clock_gettime(clock, t);
}
