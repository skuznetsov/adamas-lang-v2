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

// A nonzero selector is supplied only by a self-test VM.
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
    cmp w15, #5
    b.eq service_test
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

// A single VM checks the complete context immediately after each return.
// Keep the caller's stack live. No post-return instruction may repair a GPR.
.org 0x180
service_test:
    movz x9, #0x4000, lsl #48
    sub sp, sp, #16
    stp x1, x30, [sp]
    cmp xzr, xzr
    svc #0x1234
after_increment:
    hvc #0xadd
    // Positive minus a negative sentinel overflows. NZCV flips 0110 -> 1001.
    cmp x9, x1
    svc #0x9234
after_double:
    hvc #0xade
    b .

// Use the emergency stack before touching memory or a general register.
// Frame: result+padding, x0..x30, ESR, ELR, SPSR. A nested fault uses slot 0.
.org 0x200
dispatch_el1h:
    msr SPSel, #0
    isb
    sub sp, sp, #288
    stp x0, x1, [sp, #16]
    mrs x0, ESR_EL1
    ubfx w1, w0, #26, #6
    cmp w1, #0x15
    b.eq save_service
    ldp x0, x1, [sp, #16]
    add sp, sp, #288
    msr SPSel, #1
    b sync_el1h

save_service:
    stp x2, x3, [sp, #32]
    stp x4, x5, [sp, #48]
    stp x6, x7, [sp, #64]
    stp x8, x9, [sp, #80]
    stp x10, x11, [sp, #96]
    stp x12, x13, [sp, #112]
    stp x14, x15, [sp, #128]
    stp x16, x17, [sp, #144]
    stp x18, x19, [sp, #160]
    stp x20, x21, [sp, #176]
    stp x22, x23, [sp, #192]
    stp x24, x25, [sp, #208]
    stp x26, x27, [sp, #224]
    stp x28, x29, [sp, #240]
    stp x30, x0, [sp, #256]
    mrs x1, ELR_EL1
    mrs x2, SPSR_EL1
    stp x1, x2, [sp, #272]

    // Accept one complete (ESR, ELR, SPSR) tuple per call site.
    // SVC already records the next PC. Never advance it a second time.
    adr x3, after_increment
    cmp x1, x3
    b.ne check_double
    mov w3, #0x1234
    movk w3, #0x5600, lsl #16
    mov w4, #0x60000000
    b check_service
check_double:
    adr x3, after_double
    cmp x1, x3
    b.ne service_error
    mov w3, #0x9234
    movk w3, #0x5600, lsl #16
    mov w4, #0x90000000
check_service:
    cmp x0, x3
    b.ne service_error
    add x4, x4, #0x3c5
    cmp x2, x4
    b.ne service_error
    uxth w0, w0
    ldr w1, [sp, #16]
    mov x2, sp
    bl svc_main
    cbnz w0, service_error
    ldp w1, w2, [sp, #4]
    cbnz w1, service_error
    cbnz w2, service_error

    // The freestanding service cannot write system registers. Also check
    // the live return state against the captured pair before using ERET.
    ldp x1, x2, [sp, #272]
    mrs x3, ELR_EL1
    cmp x1, x3
    b.ne service_error
    mrs x3, SPSR_EL1
    cmp x2, x3
    b.ne service_error
    ldrsw x0, [sp]
    ldr x1, [sp, #24]
    ldp x2, x3, [sp, #32]
    ldp x4, x5, [sp, #48]
    ldp x6, x7, [sp, #64]
    ldp x8, x9, [sp, #80]
    ldp x10, x11, [sp, #96]
    ldp x12, x13, [sp, #112]
    ldp x14, x15, [sp, #128]
    ldp x16, x17, [sp, #144]
    ldp x18, x19, [sp, #160]
    ldp x20, x21, [sp, #176]
    ldp x22, x23, [sp, #192]
    ldp x24, x25, [sp, #208]
    ldp x26, x27, [sp, #224]
    ldp x28, x29, [sp, #240]
    ldr x30, [sp, #256]
    add sp, sp, #288
    eret
service_error:
    hvc #0xadf
    b .

// Current EL using SP_ELx, synchronous, is slot 4. Every other vector
// exits with an unsupported syndrome. Never branch through data.
.org 0x800
vectors:
.irp slot,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    .if \slot == 4
        b dispatch_el1h
    .else
        hvc #(0xb00 + \slot)
    .endif
    b .
    .zero 120
.endr
