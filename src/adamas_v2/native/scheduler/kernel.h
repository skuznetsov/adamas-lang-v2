#if AD_FREESTANDING
/* No kernel entry points. types.h rejects all host capabilities. */
#elif defined(__linux__) && AD_NO_ALLOC
#include "linux_kernel.h"
#else
/* Only compiler-owned code may use this private Darwin arm64 ABI. The IR
 * and final object checks both match these templates. A selector is always
 * an immediate in the same asm block as the transition to the kernel. */
#define ad_poll_wait ad_sys_poll
#if !AD_NO_ALLOC
#define ad_sys_read read
#define ad_sys_write write
#define ad_sys_close close
#define ad_sys_flags(fd) fcntl((fd), F_GETFL, 0)
#define ad_sys_poll poll
#define AD_ERROR(result) errno
#else
#define AD_ERROR(result) ((int)-(result))

#if AD_HAS_IO || AD_HAS_TIMER || AD_HAS_WATCHES
#if !defined(__APPLE__) || !defined(__arm64__)
#error Unsupported scheduler kernel ABI
#endif
_Static_assert(sizeof(long) == 8 && sizeof(struct pollfd) == 8 &&
               __builtin_offsetof(struct pollfd, events) == 4 &&
               __builtin_offsetof(struct pollfd, revents) == 6 &&
               F_GETFL == 3, "Darwin kernel argument layout");

/* XNU returns a positive errno with carry set. Normalize it before any
 * other instruction can touch the flags. x1 can hold a second result.
 * The memory clobber also orders kernel writes to user buffers. */
/* Keep the canary reload visible in each tiny entry. In timer-only
 * builds LLVM can otherwise reuse the original guard across poll. */
#define AD_KERNEL_ENTRY __attribute__((noinline, optnone))
#define AD_TRAP(number) "mov x16, #" #number "\n\tsvc #0x80"
#define AD_BSD(number) AD_TRAP(number) "\n\tcneg x0, x0, cs"
#define AD_CLOBBERS "x16", "x17", "cc", "memory"
#define AD_CALL3(number, a, b, c)                                      \
    register long x0 __asm__("x0") = (long)(a);                         \
    register long x1 __asm__("x1") = (long)(b);                         \
    register long x2 __asm__("x2") = (long)(c);                         \
    __asm__ volatile(AD_BSD(number) : "+r"(x0), "+r"(x1), "+r"(x2)      \
                     : : AD_CLOBBERS);                                 \
    return x0

static AD_KERNEL_ENTRY int ad_sys_poll(struct pollfd *fds, nfds_t count, int ms)
{
    AD_CALL3(417, fds, count, ms);
}

#if AD_HAS_IO
static AD_KERNEL_ENTRY int ad_sys_flags(int fd)
{
    register long x0 __asm__("x0") = fd;
    __asm__ volatile("mov x1, #3\n\tmov x2, #0\n\t" AD_BSD(406)
                     : "+r"(x0) : : "x1", "x2", AD_CLOBBERS);
    return (int)x0;
}

static AD_KERNEL_ENTRY int ad_sys_close(int fd)
{
    register long x0 __asm__("x0") = fd;
    __asm__ volatile(AD_BSD(399) : "+r"(x0) : : "x1", AD_CLOBBERS);
    return (int)x0;
}
#endif

#if AD_HAS_WATCHES
/* Pin the wide event record and wait flag to the private XNU ABI. */
_Static_assert(sizeof(struct kevent64_s) == 48 && _Alignof(struct kevent64_s) == 8 &&
               __builtin_offsetof(struct kevent64_s, ident) == 0 &&
               __builtin_offsetof(struct kevent64_s, filter) == 8 &&
               __builtin_offsetof(struct kevent64_s, flags) == 10 &&
               __builtin_offsetof(struct kevent64_s, fflags) == 12 &&
               __builtin_offsetof(struct kevent64_s, data) == 16 &&
               __builtin_offsetof(struct kevent64_s, udata) == 24 &&
               __builtin_offsetof(struct kevent64_s, ext) == 32 &&
               KEVENT_FLAG_IMMEDIATE == 1,
               "Darwin kevent64 argument layout");
_Static_assert(sizeof(struct timespec) == 16 &&
               __builtin_offsetof(struct timespec, tv_nsec) == 8,
               "Darwin kevent64 timeout layout");

static AD_KERNEL_ENTRY int ad_sys_kqueue(void)
{
    register long x0 __asm__("x0");
    __asm__ volatile(AD_BSD(362) : "=r"(x0) : : "x1", AD_CLOBBERS);
    return (int)x0;
}

static AD_KERNEL_ENTRY int ad_sys_kevent64(int kq, const struct kevent64_s *changes,
                                           int nc, struct kevent64_s *events, int ne,
                                           unsigned flags, const struct timespec *timeout)
{
    register long x0 __asm__("x0") = (long)kq;
    register long x1 __asm__("x1") = (long)changes;
    register long x2 __asm__("x2") = (long)nc;
    register long x3 __asm__("x3") = (long)events;
    register long x4 __asm__("x4") = (long)ne;
    register long x5 __asm__("x5") = (long)flags;
    register long x6 __asm__("x6") = (long)timeout;
    __asm__ volatile(AD_BSD(369) : "+r"(x0), "+r"(x1), "+r"(x2),
                     "+r"(x3), "+r"(x4), "+r"(x5), "+r"(x6) : : AD_CLOBBERS);
    return (int)x0;
}
#endif

#if AD_HAS_READ
static AD_KERNEL_ENTRY ssize_t ad_sys_read(int fd, void *data, size_t size)
{
    AD_CALL3(396, fd, data, size);
}
#endif
#if AD_HAS_WRITE
static AD_KERNEL_ENTRY ssize_t ad_sys_write(int fd, const void *data, size_t size)
{
    AD_CALL3(397, fd, data, size);
}
#endif

#if AD_HAS_TIMER
/* Mach traps return their result directly, independently of carry. */
static AD_KERNEL_ENTRY int ad_sys_timebase(uint32_t *base)
{
    register long x0 __asm__("x0") = (long)base;
    __asm__ volatile(AD_TRAP(-89) : "+r"(x0) : : "x1", AD_CLOBBERS);
    return (int)x0;
}

static AD_KERNEL_ENTRY uint64_t ad_sys_ticks(void)
{
    register uint64_t x0 __asm__("x0");
    __asm__ volatile(AD_TRAP(-4) : "=r"(x0) : : "x1", AD_CLOBBERS);
    return x0;
}

/* Divide first. Both remainder and numerator fit in 32 bits, so their
 * product fits in 64 bits. Refuse an unrepresentable clock sample.
 * No compiler runtime for 128-bit division is needed. */
static uint64_t ad_nanoseconds(uint64_t ticks, uint32_t numer, uint32_t denom)
{
    if (!numer || !denom)
        return 0;
    uint64_t whole = ticks / denom;
    uint64_t part = ((ticks % denom) * numer) / denom;
    if (whole > (UINT64_MAX - part) / numer)
        return 0;
    return whole * numer + part;
}
#endif
#endif
#endif
#endif
