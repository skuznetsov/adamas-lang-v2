#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "typed_pipe:%d: %s\n", __LINE__, #e); return 1; } } while (0)

static int check_pipe(int value, int expected)
{
    int p[2];
    CHECK(pipe(p) == 0);
    for (int i = 0; i < 2; ++i)
        CHECK(fcntl(p[i], F_SETFL, O_NONBLOCK) == 0);
    int32_t input = p[0], output = p[1];
    struct typed_pipe_result out = {0};
    /* The parent reads through EOF after join. Deferring the worker's
     * close until invocation cleanup would stall the second read. */
    CHECK(typed_pipe(&input, &output, value, &out) == TYPED_PIPE_OK);
    CHECK(input == -1 && output == -1);
    CHECK(out.value == expected && !out.detail && !out.cleanup);
    for (int i = 0; i < 2; ++i)
        CHECK(fcntl(p[i], F_GETFD) == -1 && errno == EBADF);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(signal(SIGPIPE, SIG_IGN) != SIG_ERR);
    CHECK(check_pipe(0, 1000) == 0);
    CHECK(check_pipe(255, 256) == 0);
    return 0;
}
