#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "duplex:%d: %s\n", __LINE__, #e); return 1; } } while (0)
struct writer_args { int read_fd; int write_fd; int error; };
static void *writer(void *arg)
{
    struct writer_args *a = (struct writer_args *)arg;
    struct timespec pause = {0, 1000000};
    int available = 1;
    /* Wait until the scheduler has consumed the first byte. */
    for (int i = 0; i < 2000 && available; ++i) {
        if (ioctl(a->read_fd, FIONREAD, &available) < 0) { a->error = 1; return NULL; }
        if (available) (void)nanosleep(&pause, NULL);
    }
    if (available) { a->error = 2; return NULL; }
    /* Leave the read suspended long enough for the channel peer to run. */
    struct timespec delay = {0, 50000000};
    (void)nanosleep(&delay, NULL);
    if (write(a->write_fd, "\x34\x56", 2) != 2) a->error = 3;
    return NULL;
}
int main(void)
{
    alarm(10);
    int p[2], flags, monitor, rest = 0;
    CHECK(pipe(p) == 0);
    flags = fcntl(p[0], F_GETFL);
    CHECK(flags >= 0 && fcntl(p[0], F_SETFL, flags | O_NONBLOCK) == 0);
    CHECK(write(p[1], "\x12", 1) == 1);
    monitor = dup(p[0]);
    CHECK(monitor >= 0);
    struct writer_args args = {p[0], p[1], 0};
    pthread_t thread;
    CHECK(pthread_create(&thread, NULL, writer, &args) == 0);
    int32_t slot = p[0];
    struct flow_result out = {0, 0, 0};
    int status = flow(&slot, -777, &out);
    CHECK(pthread_join(thread, NULL) == 0 && args.error == 0);
    CHECK(status == FLOW_OK && slot == -1 && out.value == 0x1234 && out.detail == 0 && out.cleanup == 0);
    errno = 0;
    CHECK(fcntl(p[0], F_GETFD) == -1 && errno == EBADF);
    unsigned char byte = 0;
    CHECK(ioctl(monitor, FIONREAD, &rest) == 0 && rest == 1);
    CHECK(read(monitor, &byte, 1) == 1 && byte == 0x56);
    CHECK(close(monitor) == 0 && close(p[1]) == 0);
    return 0;
}
