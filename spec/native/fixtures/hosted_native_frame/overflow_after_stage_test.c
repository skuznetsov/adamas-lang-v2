#define _DARWIN_C_SOURCE
#include "scalar_export.h"

#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

struct guarded_frame {
    uint32_t before;
    struct decoded_frame output;
    uint32_t after;
};

_Static_assert(sizeof(struct guarded_frame) == 16, "canaries surround the frame without padding");
static const struct guarded_frame untouched = {
    UINT32_C(0xf0f0f0f0), {UINT32_C(0xdeadbeef), UINT32_C(0x01234567)}, UINT32_C(0xf1f1f1f1)
};

static void on_trap(int signal)
{
    _exit(signal == SIGTRAP ? 83 : 84);
}

int main(void)
{
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core) != 0) {
        return 1;
    }
    struct guarded_frame *mapped = mmap(NULL, sizeof(*mapped), PROT_READ | PROT_WRITE,
                                        MAP_SHARED | MAP_ANON, -1, 0);
    if (mapped == MAP_FAILED) {
        return 2;
    }
    *mapped = untouched;
    const uint8_t byte = 0;
    if (adamas_decode_frame(&byte, 1, NULL) != FRAME_INVALID_ARGUMENT ||
        adamas_decode_frame(NULL, 1, &mapped->output) != FRAME_INVALID_ARGUMENT ||
        memcmp(mapped, &untouched, sizeof(*mapped)) != 0) {
        fputs("null argument reached the body or changed the result buffer\n", stderr);
        return 3;
    }

    const pid_t child = fork();
    if (child < 0) {
        return 4;
    }
    if (child == 0) {
        struct sigaction action = {.sa_handler = on_trap};
        sigemptyset(&action.sa_mask);
        if (sigaction(SIGTRAP, &action, NULL) != 0) {
            _exit(85);
        }
        (void)adamas_decode_frame(&byte, 1, &mapped->output);
        _exit(86);
    }

    int status;
    pid_t reaped;
    do {
        reaped = waitpid(child, &status, 0);
    } while (reaped < 0 && errno == EINTR);
    if (reaped != child || !WIFEXITED(status) || WEXITSTATUS(status) != 83) {
        fputs("checked underflow did not raise SIGTRAP in the C child\n", stderr);
        return 6;
    }
    if (memcmp(mapped, &untouched, sizeof(*mapped)) != 0) {
        fputs("checked trap published part of the staged frame\n", stderr);
        return 7;
    }
    if (adamas_decode_frame(&byte, 0, &mapped->output) != FRAME_OK ||
        mapped->output.kind != 28 || mapped->output.payload_size != 29 ||
        mapped->before != untouched.before || mapped->after != untouched.after) {
        fputs("the same object did not publish exactly the staged frame on success\n", stderr);
        return 8;
    }
    return munmap(mapped, sizeof(*mapped)) == 0 ? 0 : 9;
}
