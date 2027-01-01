.section .text.boot,"ax",%progbits
.globl _start
.type _start,%function
_start:
    mov x9, #0x60000
    msr SP_EL0, x9
    adr x9, vectors
    msr VBAR_EL1, x9
    isb
    mov x9, #0x80000
    mov sp, x9
    cbnz w15, probes
    sub sp, sp, #16
    mov x1, sp
    bl kernel_main
    ldp w1, w2, [sp]
    ldr w3, [sp, #8]
    add sp, sp, #16
    mrs x4, CurrentEL
    hvc #0xada
    b .
.size _start, . - _start

// A nonzero selector is supplied only by a fault self-test VM.
// No probe may fall through to a different probe or to normal completion.
.org 0x48
probes:
    cmp w15, #1
    b.eq undefined
    cmp w15, #2
    b.eq fp_trap
    cmp w15, #3
    b.eq bad_sp
    cmp w15, #4
    b.eq bad_data
    hvc #0xadc
.org 0x80
undefined:
    udf #0
    hvc #0xadc
fp_trap:
    fmov s0, wzr
    hvc #0xadc
bad_sp:
    sub sp, sp, #8
    ldr x9, [sp]
    hvc #0xadc
.org 0xa0
bad_data:
    sub x9, sp, #15
    str xzr, [x9]
    hvc #0xadc

// Save the interrupted SP without accessing it. Run on SP_EL0 at EL1t
// so a nested synchronous fault goes directly to slot 0 instead of slot 4.
.org 0x100
sync_el1h:
    mov x23, sp
    msr SPSel, #0
    isb
    mov x24, x0
    mrs x19, ESR_EL1
    mrs x20, ELR_EL1
    mrs x21, FAR_EL1
    mrs x22, SPSR_EL1
    sub sp, sp, #16
    ubfx w0, w19, #26, #6
    ubfx w1, w19, #0, #6
    mov x2, sp
    bl fault_main
    ldp w1, w2, [sp]
    ldr w3, [sp, #8]
    add sp, sp, #16
    mrs x4, CurrentEL
    hvc #0xadb
    b .

// Current EL using SP_ELx, synchronous, is slot 4. Every other vector
// exits with an unsupported syndrome. Never branch through data.
.org 0x800
vectors:
.irp slot,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    .if \slot == 4
        b sync_el1h
    .else
        hvc #(0xb00 + \slot)
    .endif
    b .
    .zero 120
.endr
