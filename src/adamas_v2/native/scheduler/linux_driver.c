/* Optional standalone test driver. Printing follows the proven invocation. */
#include <stdint.h>

extern int ad_schedule(int32_t *out);

static int emit(const char *text, long size)
{
    while (size) {
#if defined(__x86_64__)
        long written;
        __asm__ volatile("syscall" : "=a"(written)
                         : "a"(1L), "D"(1L), "S"(text), "d"(size)
                         : "rcx", "r11", "cc", "memory");
#else
        register long written __asm__("x0") = 1;
        register const char *bytes __asm__("x1") = text;
        register long count __asm__("x2") = size;
        register long number __asm__("x8") = 64;
        __asm__ volatile("svc #0" : "+r"(written)
                         : "r"(bytes), "r"(count), "r"(number) : "cc", "memory");
#endif
        if (written == -4) continue;
        if (written <= 0 || written > size) return 1;
        text += written;
        size -= written;
    }
    return 0;
}

int ad_driver(void)
{
    int32_t value;
    int status = ad_schedule(&value);
    if (status == AD_OVERFLOW) return emit("OVERFLOW\n", 9);
    if (status) return status;
    char text[12];
    char *p = text + sizeof(text);
    *--p = '\n';
    uint32_t magnitude = value < 0 ? 0u - (uint32_t)value : (uint32_t)value;
    do {
        *--p = (char)('0' + magnitude % 10);
        magnitude /= 10;
    } while (magnitude);
    if (value < 0) *--p = '-';
    return emit("VALUE ", 6) || emit(p, text + sizeof(text) - p);
}
