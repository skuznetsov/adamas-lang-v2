.section .text.boot,"ax",%progbits
.globl _start
.type _start,%function
_start:
    mov x9, #0x80000
    mov sp, x9
    sub sp, sp, #16
    mov x1, sp
    bl kernel_main
    ldp w1, w2, [sp]
    ldr w3, [sp, #8]
    add sp, sp, #16
    mrs x4, CurrentEL
    hvc #0xada
.size _start, . - _start
