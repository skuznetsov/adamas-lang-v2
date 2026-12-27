#include <stdint.h>
#include <sys/auxv.h>

#if defined(__aarch64__)
/* Linux AArch64 uses a global guard for the generated object. The executable
 * provides it when libc does not. Keep a guard supplied by libc if present. */
__attribute__((weak)) uintptr_t __stack_chk_guard;

__attribute__((constructor, no_stack_protector)) static void initialize_guard(void)
{
    if (!__stack_chk_guard) {
        const unsigned char *random = (const unsigned char *)getauxval(AT_RANDOM);
        uintptr_t value = 0;
        if (!random)
            __builtin_trap();
        /* AT_RANDOM need not have uintptr_t alignment. */
        for (unsigned i = 0; i < sizeof(value); ++i)
            value |= (uintptr_t)random[i] << (8 * i);
        if (!value)
            __builtin_trap();
        __stack_chk_guard = value;
    }
}
#endif
