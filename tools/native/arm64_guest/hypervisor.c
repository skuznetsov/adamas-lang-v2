#include <Hypervisor/Hypervisor.h>

#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <signal.h>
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
    STACK_IPA = 0x70000,
    STACK_TOP = 0x80000,
    STACK_SIZE = 64 * 1024,
    HVC_OFFSET = 0x24,
    HVC_IMMEDIATE = 0xada,
    EL1H_DAIF_MASKED = 0x3c5,
    SCTLR_ALIGN = (1 << 1) | (1 << 3), /* A and SA, with M clear */
};

_Static_assert(ADAMAS_RX_BYTES >= 40 && ADAMAS_RX_BYTES <= CODE_SIZE, "invalid guest size");

#define HVC_INSN (UINT32_C(0xd4000002) | ((uint32_t)HVC_IMMEDIATE << 5))
#define HVC_ESR UINT64_C(0x5a000ada)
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

static void report_unexpected_exception(hv_vcpu_t vcpu, hv_vcpu_exit_t *exit_info) {
    uint64_t pc = 0, esr_el1 = 0, elr_el1 = 0, far_el1 = 0;
    hv_return_t status;
    (void)fprintf(stderr, "arm64-guest: unexpected exception syndrome 0x%" PRIx64 "; ",
        exit_info->exception.syndrome);
    status = hv_vcpu_get_reg(vcpu, HV_REG_PC, &pc);
    report_reg("PC", status, pc);
    status = hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ESR_EL1, &esr_el1);
    report_reg("ESR_EL1", status, esr_el1);
    status = hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ELR_EL1, &elr_el1);
    report_reg("ELR_EL1", status, elr_el1);
    status = hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_FAR_EL1, &far_el1);
    report_reg("FAR_EL1", status, far_el1);
    (void)fputc('\n', stderr);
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

int main(int argc, char **argv) {
    int result = 1, vm_created = 0, vcpu_created = 0;
    int code_mapped = 0, stack_mapped = 0, completed = 0;
    int32_t input;
    uint8_t *code = MAP_FAILED, *stack = MAP_FAILED;
    hv_vcpu_t vcpu = 0;
    hv_vcpu_exit_t *exit_info = NULL;
    uint64_t output[5] = {0}; /* x0 through x4 */
    uint64_t pc = 0, sp = 0, pstate = 0, sctlr = 0, esr = 0;

    if (argc != 2 || argv[1][0] == '\0' ||
        (argv[1][0] != '-' && argv[1][0] != '+' &&
            (argv[1][0] < '0' || argv[1][0] > '9'))) {
        (void)fprintf(stderr,
            "arm64-guest: usage: host <signed-decimal-Int32-input> < guest-RX-bytes\n");
        goto cleanup;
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
    if (code == MAP_FAILED || stack == MAP_FAILED) {
        perror("arm64-guest: mmap guest memory");
        goto cleanup;
    }
    memset(code, 0, CODE_SIZE);
    memset(stack, 0xa5, STACK_SIZE);
    size_t code_length = fread(code, 1, ADAMAS_RX_BYTES, stdin);
    if (code_length != ADAMAS_RX_BYTES || fgetc(stdin) != EOF || ferror(stdin)) {
        (void)fprintf(stderr, "arm64-guest: expected exactly %d RX bytes\n", ADAMAS_RX_BYTES);
        goto cleanup;
    }

    uint32_t instruction = (uint32_t)code[HVC_OFFSET]
        | ((uint32_t)code[HVC_OFFSET + 1] << 8)
        | ((uint32_t)code[HVC_OFFSET + 2] << 16)
        | ((uint32_t)code[HVC_OFFSET + 3] << 24);
    if (instruction != HVC_INSN) {
        (void)fprintf(stderr, "arm64-guest: expected HVC #0xada at code offset 0x24\n");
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
    REQUIRE_HV("hv_vm_map RW/NX stack",
        hv_vm_map(stack, STACK_IPA, STACK_SIZE, HV_MEMORY_READ | HV_MEMORY_WRITE));
    stack_mapped = 1;
    REQUIRE_HV("hv_vcpu_create", hv_vcpu_create(&vcpu, &exit_info, NULL));
    vcpu_created = 1;
    REQUIRE_HV("set guest PC", hv_vcpu_set_reg(vcpu, HV_REG_PC, CODE_IPA));
    REQUIRE_HV("set EL1h masked PSTATE",
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, EL1H_DAIF_MASKED));
    REQUIRE_HV("set guest w0 input",
        hv_vcpu_set_reg(vcpu, HV_REG_X0, UINT64_C(0xa5a5a5a500000000) | (uint32_t)input));
    for (unsigned i = 1; i <= 29; ++i) {
        REQUIRE_HV("initialize guest registers",
            hv_vcpu_set_reg(vcpu, (hv_reg_t)(HV_REG_X0 + i), sentinel(i)));
    }
    REQUIRE_HV("clear initial SP_EL1", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1, 0));
    REQUIRE_HV("point vectors into the unmapped page", hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, 0));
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
    (void)alarm(5);
    hv_return_t run_result = hv_vcpu_run(vcpu);
    (void)alarm(0);
    REQUIRE_HV("hv_vcpu_run", run_result);
    if (exit_info == NULL || exit_info->reason != HV_EXIT_REASON_EXCEPTION) {
        (void)fprintf(stderr, "arm64-guest: unexpected vCPU exit reason\n");
        goto cleanup;
    }
    esr = exit_info->exception.syndrome;
    if (esr != HVC_ESR) {
        report_unexpected_exception(vcpu, exit_info);
        goto cleanup;
    }

    REQUIRE_HV("read guest PC", hv_vcpu_get_reg(vcpu, HV_REG_PC, &pc));
    for (unsigned index = 0; index < 5; ++index) {
        REQUIRE_HV("read guest result registers",
            hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + index), &output[index]));
    }
    REQUIRE_HV("read guest PSTATE", hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &pstate));
    REQUIRE_HV("read guest SP_EL1", hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &sp));
    REQUIRE_HV("read guest SCTLR_EL1",
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr));

    if (pc != CODE_IPA + HVC_OFFSET + 4 || output[4] != 4 || sp != STACK_TOP ||
        (pstate & UINT64_C(0x3cf)) != EL1H_DAIF_MASKED || (sctlr & (1 | SCTLR_ALIGN)) != SCTLR_ALIGN) {
        (void)fprintf(stderr,
            "arm64-guest: completion state mismatch pc=0x%" PRIx64
            " x4=0x%" PRIx64 " sp=0x%" PRIx64 " pstate=0x%" PRIx64
            " sctlr=0x%" PRIx64 "\n", pc, output[4], sp, pstate, sctlr);
        goto cleanup;
    }
    /* The boot stub preserves all AAPCS64 callee-saved integer registers. */
    for (unsigned i = 19; i <= 29; ++i) {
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
    if (vcpu_created && !hv_ok("hv_vcpu_destroy", hv_vcpu_destroy(vcpu))) completed = 0;
    if (stack_mapped && !hv_ok("hv_vm_unmap stack", hv_vm_unmap(STACK_IPA, STACK_SIZE))) completed = 0;
    if (code_mapped && !hv_ok("hv_vm_unmap code", hv_vm_unmap(CODE_IPA, CODE_SIZE))) completed = 0;
    if (vm_created && !hv_ok("hv_vm_destroy", hv_vm_destroy())) completed = 0;
    if (stack != MAP_FAILED && munmap(stack, STACK_SIZE) != 0) {
        perror("arm64-guest: munmap stack");
        completed = 0;
    }
    if (code != MAP_FAILED && munmap(code, CODE_SIZE) != 0) {
        perror("arm64-guest: munmap code");
        completed = 0;
    }
    if (completed) {
        (void)printf("{\"status\":%" PRId32 ",\"value\":%" PRId32
            ",\"detail\":%" PRId32 ",\"cleanup\":%" PRId32
            ",\"pc\":%" PRIu64 ",\"sp\":%" PRIu64
            ",\"el\":1,\"esr\":%" PRIu64 "}\n",
            low_i32(output[0]), low_i32(output[1]), low_i32(output[2]),
            low_i32(output[3]), pc, sp, esr);
        result = 0;
    }
    return result;
}
