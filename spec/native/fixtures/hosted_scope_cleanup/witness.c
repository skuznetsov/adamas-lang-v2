#define _DARWIN_C_SOURCE
#include "scalar_export.h"

#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

#ifdef __cplusplus
#include <type_traits>
static_assert(std::is_same_v<decltype(&exported), int32_t (*)(int32_t *, int32_t)>);
#else
_Static_assert(_Generic(&exported, int32_t (*)(int32_t *, int32_t): 1, default: 0),
               "expected a borrowed Int32 pointer, mode and Int32 result");
#endif

struct observed {
    int32_t before;
    int32_t slot;
    int32_t after;
};

static int check_call(int32_t mode, int32_t expected_result, int32_t expected_slot)
{
    struct observed state = {111, 77, 222};
    const int32_t result = exported(&state.slot, mode);
    if (result == expected_result && state.slot == expected_slot &&
        state.before == 111 && state.after == 222) {
        return 0;
    }
    fprintf(stderr, "mode %d: result %d, slot %d, guards %d/%d\n",
            (int)mode, (int)result, (int)state.slot, (int)state.before, (int)state.after);
    return 1;
}

/* A trap must preserve effects before the trap, including any completed release. */
static int check_trap(int32_t mode, int32_t expected_slot, int null_slot)
{
    struct observed *state = (struct observed *)mmap(
        NULL, sizeof(*state), PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    if (state == MAP_FAILED) {
        return 2;
    }
    state->before = 111;
    state->slot = 77;
    state->after = 222;
    const pid_t child = fork();
    if (child < 0) {
        munmap(state, sizeof(*state));
        return 2;
    }
    if (child == 0) {
        (void)exported(null_slot ? NULL : &state->slot, mode);
        _exit(86);
    }
    int status = 0;
    pid_t reaped;
    do {
        reaped = waitpid(child, &status, 0);
    } while (reaped < 0 && errno == EINTR);
    const volatile struct observed *seen = state;
    const int valid = reaped == child && WIFSIGNALED(status) && WTERMSIG(status) == SIGTRAP &&
                      seen->slot == expected_slot && seen->before == 111 && seen->after == 222;
    if (!valid) {
        fprintf(stderr, "trap mode %d: wait status %d, slot %d, guards %d/%d\n",
                (int)mode, status, (int)seen->slot, (int)seen->before, (int)seen->after);
    }
    const int unmapped = munmap(state, sizeof(*state));
    return valid && unmapped == 0 ? 0 : 1;
}

int main(void)
{
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core) != 0) {
        return 2;
    }
    if (check_call(0, -1, 1) ||        /* acquisition failed, no release */
        check_call(1, 21, 123) ||      /* fall through */
        check_call(2, 8, 123) ||       /* explicit early return */
        check_call(3, -2, 123) ||       /* explicit failure */
        check_call(4, -2, 123) ||       /* propagated failure */
        check_call(7, 7, 1243) ||      /* nested success, inner release first */
        check_call(8, -2, 1243) ||     /* nested failure, inner release first */
        check_call(9, 42, 123) ||      /* local recovery continues to return */
        check_trap(5, 12, 0) ||         /* checked overflow inside return operand */
        check_trap(6, 123, 0) ||        /* postcondition runs after release */
        check_trap(1, 77, 1)) {         /* null slot is rejected before the body */
        return 1;
    }
    return 0;
}
