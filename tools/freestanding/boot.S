.section .image, "ax", %progbits
.balign 4
.global _image_start
.type _image_start, %function
_image_start:
    b _boot_entry
    .word 0
    .quad 0x80000
    .quad __image_end - _image_start
    .quad 0x0a
    .quad 0
    .quad 0
    .quad 0
    .word 0x644d5241
    .word 0
    .space 0x800 - (. - _image_start)

_boot_entry:
    msr daifset, #0xf
    adr x9, __stack_top
    mov sp, x9
    adr x19, __result_slot

.ifdef ADAMAS_MONITOR
    mov w10, #0x5a5a
    str w10, [x19]
    mov w0, wzr
    mov x1, x19
    bl kernel_main
    tbnz w0, #0, .Lfailed
    ldr w10, [x19]
    cbnz w10, .Lfailed
.else
    mov w10, #0x5a5a
    str w10, [x19]
    mov w0, #13
    mov x1, x19
    bl kernel_main
    tbnz w0, #0, .Lfailed
    ldr w10, [x19]
    cmp w10, #40
    b.ne .Lfailed

    mov w10, #0xa5a5
    str w10, [x19]
    mov w0, #19
    mov x1, x19
    bl kernel_main
    tbnz w0, #0, .Lfailed
    ldr w10, [x19]
    cmp w10, #58
    b.ne .Lfailed
.endif

    movz w0, #0x0008
    movk w0, #0x8400, lsl #16
    hvc #0

.Lfailed:
    wfi
    b .Lfailed

.section .data, "aw", %progbits
.balign 4
.global __result_slot
__result_slot:
    .word 0

.section .stack, "aw", %progbits
.balign 16
.global __stack_bottom
__stack_bottom:
    .space 0x10000, 0
.global __stack_top
__stack_top:
