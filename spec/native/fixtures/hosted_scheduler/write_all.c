#include "scalar_export.h"
#include "replay_export.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "write_all:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define READ FORWARD_BYTES_REPLAY_READ
#define WRITE FORWARD_BYTES_REPLAY_WRITE
#define FAULT FORWARD_BYTES_REPLAY_WRITE_ERROR

static unsigned char input[4096];

static int native(int n, int offset, int size, int broken)
{
    int src[2], dst[2];
    CHECK(!pipe(src) && !pipe(dst));
    CHECK(!fcntl(src[0], F_SETFL, O_NONBLOCK) && !fcntl(dst[1], F_SETFL, O_NONBLOCK));
    if (n) CHECK(write(src[1], input, n) == n);
    CHECK(!close(src[1]));
    if (broken) CHECK(!close(dst[0]));
    int32_t feed = src[0], sink = dst[1];
    struct forward_bytes_result out;
    memset(&out, 0xff, sizeof(out));
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = forward_bytes(&feed, &sink, offset, size, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == FORWARD_BYTES_OK && !out.detail && !out.cleanup && feed == -1 && sink == -1);
    CHECK(out.value == (broken && size ? EPIPE * 10000 : size));
    if (!broken) {
        unsigned char bytes[sizeof(input) + 1];
        CHECK(read(dst[0], bytes, sizeof(bytes)) == size && !memcmp(input + offset, bytes, size));
        CHECK(!read(dst[0], bytes, 1) && !close(dst[0]));
    }
    return out.value;
}

static void add(struct forward_bytes_replay_plan *p, int ms, int slot, int op, int byte)
{
    p->events[p->count++] = (struct forward_bytes_replay_event){ms, slot, op, byte};
}

static void replay(struct forward_bytes_replay_plan *p, int offset, int size,
                   int status, int value, int detail, uint64_t time, uint64_t mask)
{
    struct forward_bytes_replay_result out;
    memset(&out, 0xff, sizeof(out));
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int rc = forward_bytes_replay(offset, size, p, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(rc == status && out.value == value && out.detail == detail && !out.cleanup);
    CHECK(p->consumed == mask && p->closed == (status == FORWARD_BYTES_REPLAY_LOST ? 1u : 3u) && p->elapsed_ms == time);
}

int main(void)
{
    alarm(15);
    CHECK(signal(SIGPIPE, SIG_IGN) != SIG_ERR);
    for (unsigned i = 0; i < sizeof(input); ++i) input[i] = (unsigned char)(i * 73 + 37);
    input[1] = 0;
    input[2] = 255;
    native(4096, 0, 4096, 0);
    native(4096, 4095, 1, 0);
    native(0, 0, 0, 0);

    /* Exercise every partition of the five-byte output, including
     * zero and high bytes at the front of a nonzero-offset slice. */
    int complete = native(7, 1, 5, 0);
    for (unsigned gaps = 0; gaps < 16; ++gaps) {
        struct forward_bytes_replay_plan p = {0};
        for (int i = 0; i < 7; ++i) add(&p, 0, 0, READ, input[i]);
        int time = 1;
        for (int i = 0; i < 5; ++i) {
            if (i && (gaps & (1u << (i - 1)))) ++time;
            add(&p, time, 1, WRITE, input[1+i]);
        }
        add(&p, time, 1, FAULT, EIO);
        replay(&p, 1, 5, FORWARD_BYTES_REPLAY_OK, complete, 0, time, 0xfff);
    }

    struct forward_bytes_replay_plan p = {0};
    for (int i = 0; i < 7; ++i) add(&p, 0, 0, READ, input[i]);
    add(&p, 0, 1, FAULT, EPIPE);
    replay(&p, 1, 5, FORWARD_BYTES_REPLAY_OK, native(7, 1, 5, 1), 0, 0, 0xff);
    replay(&p, 7, 0, FORWARD_BYTES_REPLAY_OK, native(7, 7, 0, 1), 0, 0, 0x7f);
    replay(&p, 8, 0, FORWARD_BYTES_REPLAY_INVALID, 0, 8, 0, 0x7f);
    replay(&p, 5, 3, FORWARD_BYTES_REPLAY_INVALID, 0, 3, 0, 0x7f);
    replay(&p, 0, -1, FORWARD_BYTES_REPLAY_INVALID, 0, -1, 0, 0x7f);

    for (int prefix = 0; prefix < 5; ++prefix) {
        p.count = 7;
        for (int i = 0; i < prefix; ++i) add(&p, 1, 1, WRITE, input[1+i]);
        add(&p, 1, 1, FAULT, EIO);
        uint64_t mask = (UINT64_C(1) << p.count) - 1;
        replay(&p, 1, 5, FORWARD_BYTES_REPLAY_OK, EIO * 10000 + prefix, 0, 1, mask);
        p.events[p.count-1].byte = EBADF;
        replay(&p, 1, 5, FORWARD_BYTES_REPLAY_LOST, 0, EBADF, 1, mask);
        p.events[p.count-1].op = WRITE;
        p.events[p.count-1].byte = input[1+prefix] ^ 1;
        replay(&p, 1, 5, FORWARD_BYTES_REPLAY_INVALID, 0, p.count - 1, 1, mask >> 1);
    }

    p.count = 0;
    for (int i = 0; i < 32; ++i) add(&p, 0, 0, READ, input[i]);
    for (int i = 0; i < 32; ++i) add(&p, 1, 1, WRITE, input[i]);
    replay(&p, 0, 32, FORWARD_BYTES_REPLAY_OK, native(32, 0, 32, 0), 0, 1, UINT64_MAX);
    return 0;
}
