/* Private Linux 64-bit syscall ABI. The IR and object verifiers check the
 * immediate selector and the complete transition template in each entry.
 * Linux returns negative errno directly in the result register.
 */
#if !defined(__linux__) || (!defined(__x86_64__) && !defined(__aarch64__))
#error Unsupported Linux scheduler kernel ABI
#endif
_Static_assert(sizeof(long) == 8 && sizeof(struct pollfd) == 8 &&
               __builtin_offsetof(struct pollfd, events) == 4 &&
               __builtin_offsetof(struct pollfd, revents) == 6 &&
               sizeof(struct timespec) == 16 && F_GETFL == 3 &&
               CLOCK_BOOTTIME == 7, "Linux kernel argument layout");

#if AD_HAS_WATCHES
/* Linux UAPI packs only the x86-64 event structure. Keep the user buffer
 * byte-for-byte compatible with the kernel ABI on both supported targets. */
#if defined(__x86_64__)
struct ad_ep_event { uint32_t events; uint64_t data; } __attribute__((packed));
_Static_assert(sizeof(struct ad_ep_event) == 12 &&
               __builtin_offsetof(struct ad_ep_event, data) == 4,
               "x86-64 epoll event layout");
#else
struct ad_ep_event { uint32_t events; uint64_t data; };
_Static_assert(sizeof(struct ad_ep_event) == 16 &&
               __builtin_offsetof(struct ad_ep_event, data) == 8,
               "AArch64 epoll event layout");
#endif
#endif

#define AD_KERNEL_ENTRY __attribute__((noinline, optnone))
#define AD_LINUX_STR_INNER(n) #n
#define AD_LINUX_STR(n) AD_LINUX_STR_INNER(n)

#if defined(__x86_64__)
#define AD_NR_READ 0
#define AD_NR_WRITE 1
#define AD_NR_CLOSE 3
#define AD_NR_FLAGS 72
#define AD_NR_POLL 271
#define AD_NR_CLOCK 228
#define AD_NR_EPOLL_CREATE 291
#define AD_NR_EPOLL_CTL 233
#define AD_NR_EPOLL_WAIT 281
#define AD_EPOLL_CLOEXEC 524288
#define AD_TRANSITION(n) "movl $" AD_LINUX_STR(n) ", %%eax\n\tsyscall"
#define AD_CLOBBERS "rcx", "r11", "cc", "memory"

#if AD_HAS_READ || AD_HAS_WRITE
#define AD_CALL3(n, a, b, c) do {                                      \
    long result;                                                       \
    __asm__ volatile(AD_TRANSITION(n) : "=a"(result)                  \
                     : "D"((long)(a)), "S"((long)(b)), "d"((long)(c)) \
                     : AD_CLOBBERS);                                   \
    return result;                                                     \
} while (0)
#endif
#if AD_HAS_IO
static AD_KERNEL_ENTRY int ad_sys_flags(int fd)
{
    long result;
    __asm__ volatile("movl $3, %%esi\n\txorl %%edx, %%edx\n\t" AD_TRANSITION(AD_NR_FLAGS)
                     : "=a"(result) : "D"((long)fd) : "rsi", "rdx", AD_CLOBBERS);
    return (int)result;
}
#endif

#if AD_HAS_IO || AD_HAS_WATCHES
static AD_KERNEL_ENTRY int ad_sys_close(int fd)
{
    long result;
    __asm__ volatile(AD_TRANSITION(AD_NR_CLOSE) : "=a"(result)
                     : "D"((long)fd) : AD_CLOBBERS);
    return (int)result;
}
#endif
#if AD_HAS_WATCHES
static AD_KERNEL_ENTRY int ad_sys_epoll_create(void)
{
    long result;
    __asm__ volatile("movl $" AD_LINUX_STR(AD_EPOLL_CLOEXEC) ", %%edi\n\t" AD_TRANSITION(AD_NR_EPOLL_CREATE)
                     : "=a"(result) : : "rdi", AD_CLOBBERS);
    return (int)result;
}

static AD_KERNEL_ENTRY int ad_sys_epoll_ctl(int epfd, int op, int fd, struct ad_ep_event *event)
{
    long result;
    register long r10 __asm__("r10") = (long)event;
    __asm__ volatile(AD_TRANSITION(AD_NR_EPOLL_CTL) : "=a"(result)
                     : "D"((long)epfd), "S"((long)op), "d"((long)fd), "r"(r10) : AD_CLOBBERS);
    return (int)result;
}

static AD_KERNEL_ENTRY int ad_sys_epoll_wait(int epfd, struct ad_ep_event *events, int count, int ms)
{
    long result;
    register long r10 __asm__("r10") = (long)ms;
    __asm__ volatile("xorl %%r8d, %%r8d\n\tmovl $8, %%r9d\n\t" AD_TRANSITION(AD_NR_EPOLL_WAIT)
                     : "=a"(result)
                     : "D"((long)epfd), "S"((long)events), "d"((long)count), "r"(r10)
                     : "r8", "r9", AD_CLOBBERS);
    return (int)result;
}
#endif
#if AD_HAS_IO || AD_HAS_TIMER
static AD_KERNEL_ENTRY int ad_sys_poll(struct pollfd *fds, nfds_t count, struct timespec *timeout)
{
    long result;
    /* The fourth syscall argument is the signal mask, the fifth its size. */
    __asm__ volatile("xorl %%r10d, %%r10d\n\tmovl $8, %%r8d\n\t" AD_TRANSITION(AD_NR_POLL)
                     : "=a"(result)
                     : "D"((long)fds), "S"((long)count), "d"((long)timeout)
                     : "r10", "r8", AD_CLOBBERS);
    return (int)result;
}
#endif
#if AD_HAS_TIMER
static AD_KERNEL_ENTRY int ad_sys_clock(struct timespec *ts)
{
    long result;
    __asm__ volatile("movl $7, %%edi\n\t" AD_TRANSITION(AD_NR_CLOCK)
                     : "=a"(result) : "S"((long)ts) : "rdi", AD_CLOBBERS);
    return (int)result;
}
#endif
#elif defined(__aarch64__)
#define AD_NR_READ 63
#define AD_NR_WRITE 64
#define AD_NR_CLOSE 57
#define AD_NR_FLAGS 25
#define AD_NR_POLL 73
#define AD_NR_CLOCK 113
#define AD_NR_EPOLL_CREATE 20
#define AD_NR_EPOLL_CTL 21
#define AD_NR_EPOLL_WAIT 22
#define AD_EPOLL_CLOEXEC 524288
#define AD_TRANSITION(n) "mov x8, #" AD_LINUX_STR(n) "\n\tsvc #0"
#define AD_CLOBBERS "x8", "cc", "memory"

#if AD_HAS_READ || AD_HAS_WRITE
#define AD_CALL3(n, a, b, c) do {                           \
    register long x0 __asm__("x0") = (long)(a);             \
    register long x1 __asm__("x1") = (long)(b);             \
    register long x2 __asm__("x2") = (long)(c);             \
    __asm__ volatile(AD_TRANSITION(n) : "+r"(x0)          \
                     : "r"(x1), "r"(x2) : AD_CLOBBERS);    \
    return x0;                                              \
} while (0)
#endif
#if AD_HAS_IO
static AD_KERNEL_ENTRY int ad_sys_flags(int fd)
{
    register long x0 __asm__("x0") = fd;
    __asm__ volatile("mov x1, #3\n\tmov x2, #0\n\t" AD_TRANSITION(AD_NR_FLAGS)
                     : "+r"(x0) : : "x1", "x2", AD_CLOBBERS);
    return (int)x0;
}
#endif

#if AD_HAS_IO || AD_HAS_WATCHES
static AD_KERNEL_ENTRY int ad_sys_close(int fd)
{
    register long x0 __asm__("x0") = fd;
    __asm__ volatile(AD_TRANSITION(AD_NR_CLOSE) : "+r"(x0) : : AD_CLOBBERS);
    return (int)x0;
}
#endif
#if AD_HAS_WATCHES
static AD_KERNEL_ENTRY int ad_sys_epoll_create(void)
{
    register long x0 __asm__("x0");
    __asm__ volatile("mov x0, #" AD_LINUX_STR(AD_EPOLL_CLOEXEC) "\n\t" AD_TRANSITION(AD_NR_EPOLL_CREATE)
                     : "=r"(x0) : : AD_CLOBBERS);
    return (int)x0;
}

static AD_KERNEL_ENTRY int ad_sys_epoll_ctl(int epfd, int op, int fd, struct ad_ep_event *event)
{
    register long x0 __asm__("x0") = epfd;
    register long x1 __asm__("x1") = op;
    register long x2 __asm__("x2") = fd;
    register long x3 __asm__("x3") = (long)event;
    __asm__ volatile(AD_TRANSITION(AD_NR_EPOLL_CTL) : "+r"(x0)
                     : "r"(x1), "r"(x2), "r"(x3) : AD_CLOBBERS);
    return (int)x0;
}

static AD_KERNEL_ENTRY int ad_sys_epoll_wait(int epfd, struct ad_ep_event *events, int count, int ms)
{
    register long x0 __asm__("x0") = epfd;
    register long x1 __asm__("x1") = (long)events;
    register long x2 __asm__("x2") = count;
    register long x3 __asm__("x3") = ms;
    __asm__ volatile("mov x4, #0\n\tmov x5, #8\n\t" AD_TRANSITION(AD_NR_EPOLL_WAIT)
                     : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3) : "x4", "x5", AD_CLOBBERS);
    return (int)x0;
}
#endif
#if AD_HAS_IO || AD_HAS_TIMER
static AD_KERNEL_ENTRY int ad_sys_poll(struct pollfd *fds, nfds_t count, struct timespec *timeout)
{
    register long x0 __asm__("x0") = (long)fds;
    register long x1 __asm__("x1") = (long)count;
    register long x2 __asm__("x2") = (long)timeout;
    __asm__ volatile("mov x3, #0\n\tmov x4, #8\n\t" AD_TRANSITION(AD_NR_POLL)
                     : "+r"(x0) : "r"(x1), "r"(x2) : "x3", "x4", AD_CLOBBERS);
    return (int)x0;
}
#endif
#if AD_HAS_TIMER
static AD_KERNEL_ENTRY int ad_sys_clock(struct timespec *ts)
{
    register long x0 __asm__("x0");
    register long x1 __asm__("x1") = (long)ts;
    __asm__ volatile("mov x0, #7\n\t" AD_TRANSITION(AD_NR_CLOCK)
                     : "=r"(x0) : "r"(x1) : AD_CLOBBERS);
    return (int)x0;
}
#endif
#endif

#define AD_ERROR(result) ((int)-(result))
#if AD_HAS_READ
static AD_KERNEL_ENTRY ssize_t ad_sys_read(int fd, void *data, size_t size)
{
    AD_CALL3(AD_NR_READ, fd, data, size);
}
#endif
#if AD_HAS_WRITE
static AD_KERNEL_ENTRY ssize_t ad_sys_write(int fd, const void *data, size_t size)
{
    AD_CALL3(AD_NR_WRITE, fd, data, size);
}
#endif

#if AD_HAS_IO || AD_HAS_TIMER
/* ppoll accepts an optional relative timespec and may modify it. Keep that
 * storage local; a negative millisecond timeout means an indefinite wait.
 */
static __attribute__((noinline, optnone)) int ad_poll_wait(struct pollfd *fds, nfds_t count, int ms)
{
    struct timespec timeout;
    struct timespec *p = NULL;
    if (ms >= 0) {
        timeout.tv_sec = ms / 1000;
        timeout.tv_nsec = (ms % 1000) * 1000000L;
        p = &timeout;
    }
    return ad_sys_poll(fds, count, p);
}
#endif
