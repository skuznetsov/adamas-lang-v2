#include <Hypervisor/Hypervisor.h>

#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>

enum {
    CODE_IPA = 0x40000,
    CODE_SIZE = 16 * 1024,
    VECTOR_IPA = CODE_IPA + 0x800,
    FAULT_STACK_IPA = 0x50000,
    FAULT_STACK_TOP = 0x60000,
    STACK_IPA = 0x70000,
    STACK_TOP = 0x80000,
    STACK_SIZE = 64 * 1024,
    HVC_OFFSET = 0x3c,
    FAULT_HVC_OFFSET = 0x144,
    SERVICE_FIRST_HVC_OFFSET = 0x194,
    SERVICE_SECOND_HVC_OFFSET = 0x1a0,
    SERVICE_ERROR_HVC_OFFSET = 0x348,
    HVC_IMMEDIATE = 0xada,
    FAULT_HVC_IMMEDIATE = 0xadb,
    SERVICE_FIRST_HVC_IMMEDIATE = 0xadd,
    SERVICE_SECOND_HVC_IMMEDIATE = 0xade,
    SERVICE_ERROR_HVC_IMMEDIATE = 0xadf,
    EL1H_DAIF_MASKED = 0x3c5,
    EL1T_DAIF_MASKED = 0x3c4,
    SCTLR_ALIGN = (1 << 1) | (1 << 3), /* A and SA, with M clear */
};

_Static_assert(ADAMAS_RX_BYTES >= SERVICE_ERROR_HVC_OFFSET + 4 && ADAMAS_RX_BYTES <= CODE_SIZE,
    "invalid guest size");

#define HVC_INSN (UINT32_C(0xd4000002) | ((uint32_t)HVC_IMMEDIATE << 5))
#define FAULT_HVC_INSN (UINT32_C(0xd4000002) | ((uint32_t)FAULT_HVC_IMMEDIATE << 5))
#define SERVICE_FIRST_HVC_INSN (UINT32_C(0xd4000002) | ((uint32_t)SERVICE_FIRST_HVC_IMMEDIATE << 5))
#define SERVICE_SECOND_HVC_INSN (UINT32_C(0xd4000002) | ((uint32_t)SERVICE_SECOND_HVC_IMMEDIATE << 5))
#define SERVICE_ERROR_HVC_INSN (UINT32_C(0xd4000002) | ((uint32_t)SERVICE_ERROR_HVC_IMMEDIATE << 5))
#define HVC_ESR UINT64_C(0x5a000ada)
#define FAULT_HVC_ESR UINT64_C(0x5a000adb)
#define SERVICE_FIRST_HVC_ESR UINT64_C(0x5a000add)
#define SERVICE_SECOND_HVC_ESR UINT64_C(0x5a000ade)
#define SERVICE_ERROR_HVC_ESR UINT64_C(0x5a000adf)
#define SERVICE_X15 UINT64_C(0xa5a5a5a500000005)
#define SERVICE_X9 UINT64_C(0x4000000000000000)
#define REQUIRE_HV(label, call) \
    do { if (!hv_ok((label), (call))) goto cleanup; } while (0)

static int hv_ok(const char *operation, hv_return_t value) {
    if (value == HV_SUCCESS) return 1;
    (void)fprintf(stderr, "arm64-guest: %s failed (%d)\n", operation, (int)value);
    return 0;
}

static void report_reg(const char *name, hv_return_t status, uint64_t value) {
    if (status == HV_SUCCESS) {
        (void)fprintf(stderr, "%s=0x%" PRIx64 " ", name, value);
    } else {
        (void)fprintf(stderr, "%s=<unavailable:%d> ", name, (int)status);
    }
}

/* Capture order matches x19..x22 in start.S. */
static const struct {
    hv_sys_reg_t reg;
    const char *name;
    uint64_t initial;
} saved_regs[] = {
    {HV_SYS_REG_ESR_EL1, "ESR_EL1", 0x54001234},
    {HV_SYS_REG_ELR_EL1, "ELR_EL1", 0x12345678},
    {HV_SYS_REG_FAR_EL1, "FAR_EL1", 0x123456789abc},
    {HV_SYS_REG_SPSR_EL1, "SPSR_EL1", 0x800003c5},
};
enum { SAVED_COUNT = sizeof(saved_regs) / sizeof(saved_regs[0]) };

static void report_unexpected_exception(hv_vcpu_t vcpu, hv_vcpu_exit_t *exit_info) {
    uint64_t syndrome = exit_info->exception.syndrome;
    unsigned ec = (unsigned)(syndrome >> 26) & 63;
    uint64_t value = 0;
    hv_return_t status;
    (void)fprintf(stderr, "arm64-guest: unexpected exception syndrome 0x%" PRIx64 " ", syndrome);
    status = hv_vcpu_get_reg(vcpu, HV_REG_PC, &value);
    report_reg("PC", status, value);
    if (ec == 0x20 || ec == 0x24) {
        /* A stage-2 abort does not enter the guest vector table. */
        (void)fprintf(stderr, "stage-2 abort IPA=0x%" PRIx64 "\n", exit_info->exception.physical_address);
        return;
    }
    if (syndrome == FAULT_HVC_ESR) {
        status = hv_vcpu_get_reg(vcpu, HV_REG_X1, &value);
        report_reg("guest_kind", status, value);
    } else if (syndrome == SERVICE_ERROR_HVC_ESR) {
        /* x0 holds the syndrome before dispatch, the status just after
           the call, or the result if ERET itself was removed. */
        const char *names[] = {"x0", "x1", "x2", "x3"};
        for (unsigned i = 0; i < 4; ++i) {
            status = hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + i), &value);
            report_reg(names[i], status, value);
        }
    }
    for (unsigned i = 0; i < SAVED_COUNT; ++i) {
        status = hv_vcpu_get_sys_reg(vcpu, saved_regs[i].reg, &value);
        if (status == HV_SUCCESS && value == saved_regs[i].initial) {
            (void)fprintf(stderr, "%s=<initial> ", saved_regs[i].name);
        } else {
            report_reg(saved_regs[i].name, status, value);
        }
    }
    status = hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &value);
    report_reg("SP_EL1", status, value);
    (void)fputc('\n', stderr);
}

static uint32_t load_le_u32(const uint8_t *bytes) {
    return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8)
        | ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

static uint64_t expected_fault_origin(int mode) {
    switch (mode) {
        case 1: return CODE_IPA + 0x80;
        case 2: return CODE_IPA + 0x88;
        case 3: return CODE_IPA + 0x94;
        case 4: return CODE_IPA + 0xa4;
        default: return 0;
    }
}

static uint64_t expected_el1_sp(int mode) {
    return mode == 3 ? STACK_TOP - 8 : STACK_TOP;
}

static void timeout_handler(int signal_number) {
    (void)signal_number;
    static const char message[] = "arm64-guest: guest exceeded 5-second limit\n";
    (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(124);
}

static uint64_t sentinel(unsigned reg) {
    return UINT64_C(0xa5a5a5a5a5a5a500) | reg;
}

static int32_t low_i32(uint64_t value) {
    uint32_t low = (uint32_t)value;
    int64_t signed_value = (low & UINT32_C(0x80000000))
        ? (int64_t)low - INT64_C(0x100000000) : (int64_t)low;
    return (int32_t)signed_value;
}

static uint64_t sign_extend_i32(int32_t value) {
    return (uint64_t)(int64_t)value;
}

static uint64_t expected_service_reg(unsigned reg) {
    if (reg == 9) return SERVICE_X9;
    if (reg == 15) return SERVICE_X15;
    return sentinel(reg);
}

static int verify_service_stack(const uint8_t *stack, unsigned checkpoint) {
    uint64_t first = 0, last = 0;
    size_t canary_offset = STACK_SIZE - 16;
    memcpy(&first, stack + canary_offset, sizeof(first));
    memcpy(&last, stack + canary_offset + sizeof(first), sizeof(last));
    if (first != sentinel(1) || last != sentinel(30)) {
        (void)fprintf(stderr,
            "arm64-guest: mode 5 stack canary drift checkpoint=%u first=0x%" PRIx64
            " last=0x%" PRIx64 "\n", checkpoint, first, last);
        return 0;
    }
    for (size_t i = 0; i < canary_offset; ++i) {
        if (stack[i] != UINT8_C(0xa5)) {
            (void)fprintf(stderr,
                "arm64-guest: mode 5 stack below canaries changed checkpoint=%u offset=0x%zx\n",
                checkpoint, i);
            return 0;
        }
    }
    return 1;
}

/* Read the released EL1t frame before the next exception reuses it.
   Both the guest and the Apple Silicon host use little-endian words. */
struct service_frame {
    int32_t value, detail, cleanup, padding;
    uint64_t x[31], esr, elr, spsr;
};
_Static_assert(sizeof(struct service_frame) == 288 && offsetof(struct service_frame, x) == 16 &&
    offsetof(struct service_frame, esr) == 264, "unexpected SVC frame layout");

struct service_observation {
    struct service_frame frame;
    uint64_t pc, syndrome, sp;
};

static const struct service_site {
    uint64_t hvc_esr, hvc_offset, svc_esr, flags;
} service_sites[] = {
    {SERVICE_FIRST_HVC_ESR, SERVICE_FIRST_HVC_OFFSET, 0x56001234, 0x60000000},
    {SERVICE_SECOND_HVC_ESR, SERVICE_SECOND_HVC_OFFSET, 0x56009234, 0x90000000},
};

static int verify_service_checkpoint(hv_vcpu_t vcpu, hv_vcpu_exit_t *exit_info,
    const uint8_t *stack, const uint8_t *fault_stack, unsigned index,
    uint64_t saved_x0, int64_t expected_result, struct service_observation *out) {
    const struct service_site *site = &service_sites[index];
    unsigned checkpoint = index + 1;
    uint64_t expected_elr = CODE_IPA + site->hvc_offset;
    uint64_t expected_state = site->flags | EL1H_DAIF_MASKED;
    uint64_t pstate = 0, sp_el0 = 0, vbar = 0, sctlr = 0, far = 0;

    if (exit_info == NULL || exit_info->reason != HV_EXIT_REASON_EXCEPTION) {
        (void)fprintf(stderr,
            "arm64-guest: mode 5 checkpoint=%u unexpected vCPU exit reason\n", checkpoint);
        return 0;
    }
    out->syndrome = exit_info->exception.syndrome;
    if (out->syndrome != site->hvc_esr) {
        report_unexpected_exception(vcpu, exit_info);
        return 0;
    }
    /* Reject an apparent return on overflow, even if w0 wrapped correctly. */
    if (expected_result < INT32_MIN || expected_result > INT32_MAX) {
        (void)fprintf(stderr, "arm64-guest: unexpected return on overflow at checkpoint=%u\n", checkpoint);
        return 0;
    }
    if (!hv_ok("read mode 5 guest PC", hv_vcpu_get_reg(vcpu, HV_REG_PC, &out->pc)) ||
        !hv_ok("read mode 5 guest PSTATE", hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &pstate)) ||
        !hv_ok("read mode 5 SP_EL0", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL0, &sp_el0)) ||
        !hv_ok("read mode 5 SP_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &out->sp)) ||
        !hv_ok("read mode 5 VBAR_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, &vbar)) ||
        !hv_ok("read mode 5 SCTLR_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr)) ||
        !hv_ok("read mode 5 FAR_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_FAR_EL1, &far))) {
        return 0;
    }
    if (out->pc != expected_elr + 4 || pstate != expected_state || sp_el0 != FAULT_STACK_TOP ||
        out->sp != STACK_TOP - 16 || vbar != VECTOR_IPA || far != saved_regs[2].initial ||
        (sctlr & (1 | SCTLR_ALIGN)) != SCTLR_ALIGN) {
        (void)fprintf(stderr,
            "arm64-guest: mode 5 checkpoint state drift checkpoint=%u pc=0x%" PRIx64
            " expected_pc=0x%" PRIx64 " pstate=0x%" PRIx64 " expected_state=0x%" PRIx64
            " sp_el1=0x%" PRIx64 " sp_el0=0x%" PRIx64 " vbar=0x%" PRIx64
            " sctlr=0x%" PRIx64 " far=0x%" PRIx64 "\n",
            checkpoint, out->pc, expected_elr + 4, pstate, expected_state,
            out->sp, sp_el0, vbar, sctlr, far);
        return 0;
    }
    if (!verify_service_stack(stack, checkpoint)) return 0;
    struct service_frame *frame = &out->frame;
    memcpy(frame, fault_stack + STACK_SIZE - sizeof(*frame), sizeof(*frame));
    for (unsigned reg = 0; reg <= 30; ++reg) {
        uint64_t actual = 0;
        uint64_t expected = reg == 0 ? (uint64_t)expected_result : expected_service_reg(reg);
        if (!hv_ok("read mode 5 guest register",
            hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + reg), &actual))) {
            return 0;
        }
        if (actual != expected) {
            (void)fprintf(stderr,
                "arm64-guest: mode 5 register drift checkpoint=%u x%u expected=0x%" PRIx64
                " actual=0x%" PRIx64 "\n", checkpoint, reg, expected, actual);
            return 0;
        }
        if (reg == 0) expected = saved_x0;
        if (frame->x[reg] != expected) {
            (void)fprintf(stderr,
                "arm64-guest: mode 5 context drift checkpoint=%u saved_x%u"
                " expected=0x%" PRIx64 " actual=0x%" PRIx64 "\n",
                checkpoint, reg, expected, frame->x[reg]);
            return 0;
        }
    }
    if (frame->value != expected_result || frame->detail != 0 || frame->cleanup != 0 ||
        frame->esr != site->svc_esr || frame->elr != expected_elr || frame->spsr != expected_state) {
        (void)fprintf(stderr,
            "arm64-guest: mode 5 SVC context drift checkpoint=%u value=%" PRId32
            " detail=%" PRId32 " cleanup=%" PRId32 " ESR=0x%" PRIx64
            " ELR=0x%" PRIx64 " SPSR=0x%" PRIx64 "\n",
            checkpoint, frame->value, frame->detail, frame->cleanup,
            frame->esr, frame->elr, frame->spsr);
        return 0;
    }
    return 1;
}

int main(int argc, char **argv) {
    int result = 1, vm_created = 0, vcpu_created = 0;
    int code_mapped = 0, stack_mapped = 0, fault_stack_mapped = 0, completed = 0;
    int mode = 0, fault_result = 0;
    int32_t input;
    struct service_observation services[2] = {0};
    uint8_t *code = MAP_FAILED, *stack = MAP_FAILED, *fault_stack = MAP_FAILED;
    hv_vcpu_t vcpu = 0;
    hv_vcpu_exit_t *exit_info = NULL;
    uint64_t output[5] = {0}; /* x0 through x4 */
    uint64_t pc = 0, sp = 0, pstate = 0, sctlr = 0, vbar = 0, esr = 0;
    uint64_t fault_esr = 0, fault_elr = 0, fault_far = 0, fault_spsr = 0, fault_sp = 0;
    uint64_t original_x0 = 0, original_x0_out = 0, sp_el1 = 0, sp_el0 = 0;
    uint64_t live[SAVED_COUNT] = {0};

    if ((argc != 2 && argc != 3) || argv[1][0] == '\0' ||
        (argv[1][0] != '-' && argv[1][0] != '+' &&
            (argv[1][0] < '0' || argv[1][0] > '9'))) {
        (void)fprintf(stderr,
            "arm64-guest: usage: host <signed-decimal-Int32-input> [1|2|3|4|5] < guest-RX-bytes\n");
        goto cleanup;
    }
    if (argc == 3) {
        if (argv[2][0] < '1' || argv[2][0] > '5' || argv[2][1] != '\0') {
            (void)fprintf(stderr, "arm64-guest: mode must be exactly 1, 2, 3, 4, or 5\n");
            goto cleanup;
        }
        mode = argv[2][0] - '0';
    }
    errno = 0;
    char *end = NULL;
    intmax_t parsed = strtoimax(argv[1], &end, 10);
    if (errno == ERANGE || end == argv[1] || *end != '\0' ||
        parsed < INT32_MIN || parsed > INT32_MAX) {
        (void)fprintf(stderr, "arm64-guest: input is not a signed decimal Int32\n");
        goto cleanup;
    }
    input = (int32_t)parsed;

    int hv_support = 0;
    size_t support_size = sizeof(hv_support);
    if (sysctlbyname("kern.hv_support", &hv_support, &support_size, NULL, 0) != 0) {
        perror("arm64-guest: sysctl kern.hv_support");
        goto cleanup;
    }
    if (hv_support != 1) {
        (void)fprintf(stderr, "arm64-guest: Hypervisor.framework unavailable\n");
        goto cleanup;
    }

    code = mmap(NULL, CODE_SIZE, PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANON, -1, 0);
    stack = mmap(NULL, STACK_SIZE, PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANON, -1, 0);
    fault_stack = mmap(NULL, STACK_SIZE, PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANON, -1, 0);
    if (code == MAP_FAILED || stack == MAP_FAILED || fault_stack == MAP_FAILED) {
        perror("arm64-guest: mmap guest memory");
        goto cleanup;
    }
    memset(code, 0, CODE_SIZE);
    memset(stack, 0xa5, STACK_SIZE);
    memset(fault_stack, 0xa5, STACK_SIZE);
    size_t code_length = fread(code, 1, ADAMAS_RX_BYTES, stdin);
    if (code_length != ADAMAS_RX_BYTES || fgetc(stdin) != EOF || ferror(stdin)) {
        (void)fprintf(stderr, "arm64-guest: expected exactly %d RX bytes\n", ADAMAS_RX_BYTES);
        goto cleanup;
    }

    if (load_le_u32(code + HVC_OFFSET) != HVC_INSN ||
        load_le_u32(code + FAULT_HVC_OFFSET) != FAULT_HVC_INSN) {
        (void)fprintf(stderr,
            "arm64-guest: expected HVC #0xada at 0x3c and HVC #0xadb at 0x144\n");
        goto cleanup;
    }
    if (mode == 5 &&
        (load_le_u32(code + SERVICE_FIRST_HVC_OFFSET) != SERVICE_FIRST_HVC_INSN ||
         load_le_u32(code + SERVICE_SECOND_HVC_OFFSET) != SERVICE_SECOND_HVC_INSN ||
         load_le_u32(code + SERVICE_ERROR_HVC_OFFSET) != SERVICE_ERROR_HVC_INSN)) {
        (void)fprintf(stderr,
            "arm64-guest: mode 5 expected HVC #0xadd at 0x194, #0xade at 0x1a0,"
            " and #0xadf at 0x348\n");
        goto cleanup;
    }
    __builtin___clear_cache((char *)code, (char *)code + CODE_SIZE);
    if (mprotect(code, CODE_SIZE, PROT_READ) != 0) {
        perror("arm64-guest: mprotect guest code read-only");
        goto cleanup;
    }

    REQUIRE_HV("hv_vm_create", hv_vm_create(NULL));
    vm_created = 1;
    REQUIRE_HV("hv_vm_map RX code",
        hv_vm_map(code, CODE_IPA, CODE_SIZE, HV_MEMORY_READ | HV_MEMORY_EXEC));
    code_mapped = 1;
    REQUIRE_HV("hv_vm_map RW/NX fault stack",
        hv_vm_map(fault_stack, FAULT_STACK_IPA, STACK_SIZE, HV_MEMORY_READ | HV_MEMORY_WRITE));
    fault_stack_mapped = 1;
    REQUIRE_HV("hv_vm_map RW/NX stack",
        hv_vm_map(stack, STACK_IPA, STACK_SIZE, HV_MEMORY_READ | HV_MEMORY_WRITE));
    stack_mapped = 1;
    REQUIRE_HV("hv_vcpu_create", hv_vcpu_create(&vcpu, &exit_info, NULL));
    vcpu_created = 1;
    REQUIRE_HV("set guest PC", hv_vcpu_set_reg(vcpu, HV_REG_PC, CODE_IPA));
    REQUIRE_HV("set EL1h masked PSTATE",
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, EL1H_DAIF_MASKED));
    original_x0 = UINT64_C(0xa5a5a5a500000000) | (uint32_t)input;
    REQUIRE_HV("set guest w0 input", hv_vcpu_set_reg(vcpu, HV_REG_X0, original_x0));
    for (unsigned i = 1; i <= 30; ++i) {
        REQUIRE_HV("initialize guest registers",
            hv_vcpu_set_reg(vcpu, (hv_reg_t)(HV_REG_X0 + i), sentinel(i)));
    }
    REQUIRE_HV("set probe mode", hv_vcpu_set_reg(vcpu, HV_REG_X15, mode == 5 ? SERVICE_X15 : (uint64_t)mode));
    for (unsigned i = 0; i < SAVED_COUNT; ++i) {
        REQUIRE_HV("initialize exception state", hv_vcpu_set_sys_reg(vcpu, saved_regs[i].reg, saved_regs[i].initial));
        REQUIRE_HV("verify initial exception state", hv_vcpu_get_sys_reg(vcpu, saved_regs[i].reg, &live[i]));
        if (live[i] != saved_regs[i].initial) {
            (void)fprintf(stderr, "arm64-guest: exception register %u initialization mismatch\n", i);
            goto cleanup;
        }
    }
    REQUIRE_HV("clear initial SP_EL0", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL0, 0));
    REQUIRE_HV("clear initial SP_EL1", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1, 0));
    REQUIRE_HV("clear initial VBAR_EL1", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, 0));
    REQUIRE_HV("trap FP and SIMD", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CPACR_EL1, 0));
    REQUIRE_HV("disable MMU and check alignment", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, SCTLR_ALIGN));

    struct sigaction action = {0};
    action.sa_handler = timeout_handler;
    sigset_t timeout;
    if (sigemptyset(&action.sa_mask) != 0 || sigaction(SIGALRM, &action, NULL) != 0 ||
        sigemptyset(&timeout) != 0 || sigaddset(&timeout, SIGALRM) != 0 ||
        sigprocmask(SIG_UNBLOCK, &timeout, NULL) != 0) {
        perror("arm64-guest: installing execution timeout");
        goto cleanup;
    }
    if (mode == 5) {
        /* One time budget and one vCPU. Never repair registers between calls. */
        (void)alarm(5);
        for (unsigned i = 0; i < 2; ++i) {
            REQUIRE_HV("run SVC probe", hv_vcpu_run(vcpu));
            uint64_t saved_x0 = i == 0 ? original_x0 : sign_extend_i32(services[0].frame.value);
            int64_t expected = i == 0 ? (int64_t)input + 1 : (int64_t)services[0].frame.value * 2;
            if (!verify_service_checkpoint(vcpu, exit_info, stack, fault_stack, i,
                    saved_x0, expected, &services[i])) goto cleanup;
        }
        completed = 1;
        goto cleanup;
    }
    (void)alarm(5);
    hv_return_t run_result = hv_vcpu_run(vcpu);
    (void)alarm(0);
    REQUIRE_HV("hv_vcpu_run", run_result);
    if (exit_info == NULL || exit_info->reason != HV_EXIT_REASON_EXCEPTION) {
        (void)fprintf(stderr, "arm64-guest: unexpected vCPU exit reason\n");
        goto cleanup;
    }
    esr = exit_info->exception.syndrome;
    if (esr == HVC_ESR) {
        if (mode != 0) {
            (void)fprintf(stderr,
                "arm64-guest: fault mode %d reached normal HVC instead of a fault completion\n",
                mode);
            goto cleanup;
        }
    } else if (esr == FAULT_HVC_ESR) {
        if (mode == 0) {
            report_unexpected_exception(vcpu, exit_info);
            goto cleanup;
        }
        fault_result = 1;
    } else {
        report_unexpected_exception(vcpu, exit_info);
        goto cleanup;
    }

    REQUIRE_HV("read guest PC", hv_vcpu_get_reg(vcpu, HV_REG_PC, &pc));
    for (unsigned index = 0; index < 5; ++index) {
        REQUIRE_HV("read guest result registers",
            hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + index), &output[index]));
    }
    REQUIRE_HV("read guest PSTATE", hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &pstate));
    REQUIRE_HV("read guest SP_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &sp_el1));
    REQUIRE_HV("read guest SP_EL0", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL0, &sp_el0));
    REQUIRE_HV("read guest VBAR_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, &vbar));
    REQUIRE_HV("read guest SCTLR_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr));
    for (unsigned i = 0; i < SAVED_COUNT; ++i) {
        REQUIRE_HV("read exception state", hv_vcpu_get_sys_reg(vcpu, saved_regs[i].reg, &live[i]));
        if (!fault_result && live[i] != saved_regs[i].initial) {
            (void)fprintf(stderr, "arm64-guest: unexpected change to exception register %u\n", i);
            goto cleanup;
        }
    }

    uint64_t expected_pc = CODE_IPA + (fault_result ? FAULT_HVC_OFFSET : HVC_OFFSET) + 4;
    uint64_t expected_state = fault_result ? EL1T_DAIF_MASKED : EL1H_DAIF_MASKED;
    sp = fault_result ? sp_el0 : sp_el1;
    if (pc != expected_pc || output[4] != 4 || vbar != VECTOR_IPA ||
        sp_el0 != FAULT_STACK_TOP || sp_el1 != expected_el1_sp(mode) ||
        (pstate & UINT64_C(0x1003df)) != expected_state || (sctlr & (1 | SCTLR_ALIGN)) != SCTLR_ALIGN) {
        (void)fprintf(stderr,
            "arm64-guest: completion state mismatch pc=0x%" PRIx64
            " x4=0x%" PRIx64 " sp_el1=0x%" PRIx64 " sp_el0=0x%" PRIx64
            " vbar=0x%" PRIx64 " pstate=0x%" PRIx64 " sctlr=0x%" PRIx64 "\n",
            pc, output[4], sp_el1, sp_el0, vbar, pstate, sctlr);
        goto cleanup;
    }
    if (fault_result) {
        uint64_t captured[5] = {0};
        fault_esr = live[0];
        fault_elr = live[1];
        fault_far = live[2];
        fault_spsr = live[3];
        for (unsigned i = 0; i < 5; ++i) {
            REQUIRE_HV("read fault-captured register",
                hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + 19 + i), &captured[i]));
        }
        REQUIRE_HV("read original x0 check", hv_vcpu_get_reg(vcpu, HV_REG_X24, &original_x0_out));
        fault_sp = captured[4];
        if (low_i32(output[0]) != 0 || output[1] != (uint64_t)mode || output[2] != 0 || output[3] != 0 ||
            original_x0_out != original_x0 || captured[0] != fault_esr || captured[1] != fault_elr ||
            captured[2] != fault_far || captured[3] != fault_spsr ||
            fault_elr != expected_fault_origin(mode) || fault_sp != sp_el1) {
            (void)fprintf(stderr,
                "arm64-guest: fault capture mismatch mode=%d kind=0x%" PRIx64
                " x0=0x%" PRIx64 " x2=0x%" PRIx64 " x3=0x%" PRIx64
                " x24=0x%" PRIx64 " ESR=0x%" PRIx64 " ELR=0x%" PRIx64
                " FAR=0x%" PRIx64 " SPSR=0x%" PRIx64 " interrupted_sp=0x%" PRIx64 "\n",
                mode, output[1], output[0], output[2], output[3], original_x0_out,
                fault_esr, fault_elr, fault_far, fault_spsr, fault_sp);
            goto cleanup;
        }
    }
    /* The fault bridge uses x19..x24 for the independently checked capture. */
    for (unsigned i = fault_result ? 25 : 19; i <= 29; ++i) {
        uint64_t value = 0;
        REQUIRE_HV("read preserved guest register",
            hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + i), &value));
        if (value != sentinel(i)) {
            (void)fprintf(stderr, "arm64-guest: clobbered x%u\n", i);
            goto cleanup;
        }
    }
    completed = 1;

cleanup:
    (void)alarm(0);
    if (vcpu_created && !hv_ok("hv_vcpu_destroy", hv_vcpu_destroy(vcpu))) completed = 0;
    if (stack_mapped && !hv_ok("hv_vm_unmap stack", hv_vm_unmap(STACK_IPA, STACK_SIZE))) completed = 0;
    if (fault_stack_mapped && !hv_ok("hv_vm_unmap fault stack",
        hv_vm_unmap(FAULT_STACK_IPA, STACK_SIZE))) completed = 0;
    if (code_mapped && !hv_ok("hv_vm_unmap code", hv_vm_unmap(CODE_IPA, CODE_SIZE))) completed = 0;
    if (vm_created && !hv_ok("hv_vm_destroy", hv_vm_destroy())) completed = 0;
    if (stack != MAP_FAILED && munmap(stack, STACK_SIZE) != 0) {
        perror("arm64-guest: munmap stack");
        completed = 0;
    }
    if (fault_stack != MAP_FAILED && munmap(fault_stack, STACK_SIZE) != 0) {
        perror("arm64-guest: munmap fault stack");
        completed = 0;
    }
    if (code != MAP_FAILED && munmap(code, CODE_SIZE) != 0) {
        perror("arm64-guest: munmap code");
        completed = 0;
    }
    if (completed && mode == 5) {
        const struct service_frame *first = &services[0].frame, *last = &services[1].frame;
        (void)printf("{\"status\":0,\"value\":%" PRId32
            ",\"detail\":0,\"cleanup\":0,\"pc\":%" PRIu64
            ",\"sp\":%" PRIu64 ",\"el\":1,\"esr\":%" PRIu64
            ",\"first\":%" PRId32 ",\"svc_esrs\":[%" PRIu64 ",%" PRIu64
            "],\"svc_elrs\":[%" PRIu64 ",%" PRIu64
            "],\"svc_spsrs\":[%" PRIu64 ",%" PRIu64 "]}\n",
            last->value, services[1].pc, services[1].sp, services[1].syndrome, first->value,
            first->esr, last->esr, first->elr, last->elr, first->spsr, last->spsr);
        return 0;
    }
    if (completed) {
        (void)printf("{\"status\":%" PRId32 ",\"value\":%" PRId32
            ",\"detail\":%" PRId32 ",\"cleanup\":%" PRId32
            ",\"pc\":%" PRIu64 ",\"sp\":%" PRIu64
            ",\"el\":1,\"esr\":%" PRIu64,
            low_i32(output[0]), low_i32(output[1]), low_i32(output[2]),
            low_i32(output[3]), pc, sp, esr);
        if (fault_result) {
            (void)printf(",\"fault_esr\":%" PRIu64 ",\"fault_elr\":%" PRIu64
                ",\"fault_far\":%" PRIu64 ",\"fault_spsr\":%" PRIu64
                ",\"fault_sp\":%" PRIu64,
                fault_esr, fault_elr, fault_far, fault_spsr, fault_sp);
        }
        (void)puts("}");
        result = fault_result ? 2 : 0;
    }
    return result;
}
