/* Static Linux entry. No CRT, dynamic loader or libc. The kernel supplies
 * argc, argv[], envp[] and auxv on the initial stack. Fail before calling
 * any protected function if AT_RANDOM or the guard setup is unavailable.
 */
#ifdef AD_HARNESS
#define AD_ENTRY ad_driver
#else
#define AD_ENTRY main
#endif

.text
.globl _start
.type _start,@function
_start:
#if defined(__x86_64__)
    mov (%rsp), %rcx
    lea 16(%rsp,%rcx,8), %rsi
1:  lodsq
    test %rax, %rax
    jne 1b
2:  lodsq
    test %rax, %rax
    je 9f
    mov %rax, %rcx
    lodsq
    cmp $25, %rcx
    jne 2b
    test %rax, %rax
    je 9f
    mov (%rax), %rax
    test %rax, %rax
    je 9f
    lea ad_tls(%rip), %rsi
    mov %rax, 40(%rsi)
    mov $0x1002, %edi /* ARCH_SET_FS */
    mov $158, %eax    /* arch_prctl */
    syscall
    test %rax, %rax
    jne 9f
    call AD_ENTRY
    mov %eax, %edi
    mov $60, %eax     /* exit */
    syscall
9:  ud2
#elif defined(__aarch64__)
    ldr x0, [sp]
    add x1, sp, x0, lsl #3
    add x1, x1, #16
1:  ldr x0, [x1], #8
    cbnz x0, 1b
2:  ldp x0, x2, [x1], #16
    cbz x0, 9f
    cmp x0, #25
    b.ne 2b
    cbz x2, 9f
    ldr x2, [x2]
    cbz x2, 9f
    adrp x1, __stack_chk_guard
    str x2, [x1, :lo12:__stack_chk_guard]
    bl AD_ENTRY
    mov x8, #93      /* exit */
    svc #0
9:  brk #1
#else
#error Unsupported Linux entry
#endif
.size _start, .-_start

#ifdef AD_HARNESS
/* The optional printing driver has its own protected frame. The scheduler
 * always binds its failure edges to the verified local symbol in its ELF. */
.globl __stack_chk_fail
.hidden __stack_chk_fail
.type __stack_chk_fail,@function
__stack_chk_fail:
#if defined(__x86_64__)
    ud2
#else
    brk #1
#endif
.size __stack_chk_fail, .-__stack_chk_fail
#endif

.bss
.balign 16
#if defined(__x86_64__)
ad_tls:
    .zero 48
#else
.globl __stack_chk_guard
.hidden __stack_chk_guard
.type __stack_chk_guard,@object
__stack_chk_guard:
    .zero 8
.size __stack_chk_guard, 8
#endif
.section .note.GNU-stack,"",@progbits
