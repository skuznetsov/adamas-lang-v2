/* Each close releases the number before reporting failure. Another reader
 * must still be able to finish with its own typed work and cleanup errors. */
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

static int spare, pipes[3][2], closes[3];

int close(int fd)
{
    int i = 0;
    while (i < 3 && pipes[i][0] != fd) ++i;
    if (i == 3 || ++closes[i] != 1 || dup2(spare, fd) != fd) _exit(90);
    errno = i == 0 ? EINTR : EIO;
    return -1;
}

int main(void)
{
    alarm(10);
    struct pump_task tasks[3] = {0};
    spare = open("/dev/null", O_RDONLY);
    if (spare < 0) return 1;
    for (int i = 0; i < 3; ++i) {
        if (pipe(pipes[i]) || fcntl(pipes[i][0], F_SETFL, O_NONBLOCK) ||
            write(pipes[i][1], "a", 1) != 1) return 2;
        tasks[i].slot = pipes[i][0];
    }
    if (pump_run(tasks, 3, 0) != PUMP_PENDING) return 3;
    for (int i = 0; i < 2; ++i) {
        struct pump_task *t = &tasks[i];
        t->status = pump(&t->state, PUMP_CANCEL, NULL, &t->result);
        if (t->status != PUMP_CLOSE_FAILED || t->result != (i == 0 ? EINTR : EIO)) return 4;
    }
    /* Drop the final writer. Its reader retained exactly one byte. */
    if (dup2(spare, pipes[2][1]) != pipes[2][1] || pump_run(tasks, 3, -1) != PUMP_DONE) return 5;
    if (tasks[2].status != PUMP_DONE || tasks[2].result != -5100 - EIO) return 6;
    if (pump_run(tasks, 3, 0) != PUMP_DONE) return 7;
    for (int i = 0; i < 3; ++i) {
        if (closes[i] != 1 || fcntl(pipes[i][0], F_GETFD) < 0 ||
            pump(&tasks[i].state, PUMP_CANCEL, NULL, &tasks[i].result) != PUMP_INVALID) return 8;
    }
    return 0;
}
