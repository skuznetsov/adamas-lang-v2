#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "race:%d: %s\n", __LINE__, #e); return 1; } } while (0)

struct input { int left, right, writer, sent; };

static void *send_tail(void *arg) {
    struct input *f = arg;
    /* Both readers must have parked on a partial word before the winner
     * can finish. The runnable spinner keeps the ready queue nonempty. */
    for (int i = 0; i < 2000; ++i) {
        int a, b;
        if (ioctl(f->left, FIONREAD, &a) || ioctl(f->right, FIONREAD, &b)) return NULL;
        if (!a && !b) {
            f->sent = write(f->writer, "\x34", 1) == 1;
            return NULL;
        }
        struct timespec pause = {0, 1000000};
        (void)nanosleep(&pause, NULL);
    }
    return NULL;
}

int main(void) {
    alarm(10);
    int a[2], b[2];
    CHECK(pipe(a) == 0 && pipe(b) == 0);
    CHECK(fcntl(a[0], F_SETFL, O_NONBLOCK) == 0);
    int32_t left = a[0], right = b[0], alias = left;
    struct race_result out = {0};
    CHECK(race(&left, &right, &out) == RACE_INVALID);
    CHECK(race(&left, &left, &out) == RACE_INVALID);
    CHECK(race(&left, &alias, &out) == RACE_INVALID);
    CHECK(race(&left, &out.cleanup, &out) == RACE_INVALID);
    CHECK(left == a[0] && right == b[0] && alias == left);
    CHECK(fcntl(b[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(write(a[1], "a", 1) == 1 && write(b[1], "\x12", 1) == 1);
    struct input input = {a[0], b[0], b[1], 0};
    pthread_t sender;
    CHECK(pthread_create(&sender, NULL, send_tail, &input) == 0);
    int status = race(&left, &right, &out);
    CHECK(pthread_join(sender, NULL) == 0 && input.sent);
    CHECK(status == RACE_OK && out.value == 0x1234 && !out.detail && !out.cleanup);
    CHECK(left == -1 && right == -1);
    CHECK(fcntl(a[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(fcntl(b[0], F_GETFD) == -1 && errno == EBADF);
    CHECK(close(a[1]) == 0 && close(b[1]) == 0);
    return 0;
}
