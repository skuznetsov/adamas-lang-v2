/* Corrupt the guard after the generated scheduler has entered a timed wait.
 * The isolated child must reach the generated local trap. A normal return,
 * an unrelated signal, or a trap before the mutation fails the witness.
 * Only the mutating signal handler must return with a changed guard.
 * The trap observer exits directly.
 */
#define _GNU_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__aarch64__)
extern uintptr_t __stack_chk_guard;
#elif !defined(__x86_64__)
#error Unsupported Linux witness architecture
#endif

static volatile sig_atomic_t changed;

__attribute__((no_stack_protector)) static void change_guard(int sig)
{
    (void)sig;
    if (changed) _exit(45);
    changed = 1;
    alarm(5);
#if defined(__x86_64__)
    /* glibc and musl use the x86-64 TLS canary at FS:0x28. */
    __asm__ volatile("xorq $0x100, %%fs:0x28" ::: "memory", "cc");
#else
    *(volatile uintptr_t *)&__stack_chk_guard ^= (uintptr_t)0x100;
#endif
}

static void observe_trap(int sig, siginfo_t *info, void *context)
{
    (void)context;
    if (!changed || !info || !info->si_addr)
        _exit(41);
#if defined(__x86_64__)
    const unsigned char *pc = (const unsigned char *)info->si_addr;
    if (sig != SIGILL || pc[0] != 0x0f || pc[1] != 0x0b)
        _exit(42);
#else
    uint32_t instruction = *(const uint32_t *)info->si_addr;
    if (sig != SIGTRAP || (instruction & UINT32_C(0xffe0001f)) != UINT32_C(0xd4200000))
        _exit(42);
#endif
    _exit(0);
}

static void child(void)
{
    struct sigaction change = {0}, trap = {0};
    change.sa_handler = change_guard;
    trap.sa_sigaction = observe_trap;
    trap.sa_flags = SA_SIGINFO;
    if (sigemptyset(&change.sa_mask) || sigemptyset(&trap.sa_mask) ||
        sigaction(SIGALRM, &change, NULL) ||
        sigaction(SIGILL, &trap, NULL) || sigaction(SIGTRAP, &trap, NULL))
        _exit(43);
    struct itimerval timer = {{0, 0}, {0, 25000}};
    if (setitimer(ITIMER_REAL, &timer, NULL))
        _exit(43);
    struct sentinel_result out;
    (void)sentinel(&out);
    _exit(44);
}

int main(void)
{
    /* A heavily descheduled child may receive SIGALRM before entering the
     * export. A normal return then permits a fresh isolated attempt. */
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        pid_t pid = fork();
        if (pid < 0)
            return 1;
        if (!pid)
            child();
        int status;
        pid_t waited;
        do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
        if (waited != pid || !WIFEXITED(status))
            return 1;
        if (WEXITSTATUS(status) == 0)
            return 0;
        if (WEXITSTATUS(status) != 44)
            return 1;
    }
    return 1;
}
