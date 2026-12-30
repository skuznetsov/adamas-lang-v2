#define _POSIX_C_SOURCE 200809L
#include "scalar_export.h"
#include "replay_export.h"
#include <string.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "exact_regions:%d: %s\n", __LINE__, #e); return 1; } } while (0)

enum input_kind {
    FULL_FRAME,
    EOF_BEFORE_HEADER,
    EOF_AFTER_HEADER_BYTE,
    EOF_AFTER_TWO_PAYLOAD_BYTES,
    EMPTY_FRAME,
    OVERSIZED_FRAME,
    PEER_RESET
};

static const unsigned char frame[] = {0, 5, 200, 200, 200, 0, 0};

static int closed_fd(int fd)
{
    errno = 0;
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

static int make_input(enum input_kind kind, int32_t *slot)
{
    int input, peer;

    if (kind == PEER_RESET) {
        int listener = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in address = {0};
        socklen_t address_size = sizeof(address);
        CHECK(listener >= 0);
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(UINT32_C(0x7f000001));
        address.sin_port = 0;
        CHECK(bind(listener, (struct sockaddr *)&address, sizeof(address)) == 0);
        CHECK(listen(listener, 1) == 0);
        CHECK(getsockname(listener, (struct sockaddr *)&address, &address_size) == 0);

        peer = socket(AF_INET, SOCK_STREAM, 0);
        CHECK(peer >= 0);
        CHECK(connect(peer, (struct sockaddr *)&address, address_size) == 0);
        input = accept(listener, NULL, NULL);
        CHECK(input >= 0);
        CHECK(close(listener) == 0);
        struct linger abortive_close = {1, 0};
        CHECK(setsockopt(peer, SOL_SOCKET, SO_LINGER, &abortive_close,
                         sizeof(abortive_close)) == 0);
        CHECK(close(peer) == 0);
    } else {
        int sockets[2];
        CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
        input = sockets[0];
        peer = sockets[1];

        size_t byte_count = 0;
        switch (kind) {
        case FULL_FRAME:
            byte_count = sizeof(frame);
            break;
        case EOF_BEFORE_HEADER:
            byte_count = 0;
            break;
        case EOF_AFTER_HEADER_BYTE:
            byte_count = 1;
            break;
        case EOF_AFTER_TWO_PAYLOAD_BYTES:
            byte_count = 4; /* two-byte header and two of five payload bytes */
            break;
        case EMPTY_FRAME:
        case OVERSIZED_FRAME: {
            unsigned char high = kind == EMPTY_FRAME ? 0 : 1;
            unsigned char length[] = {high, high}; /* 0 or 257 */
            CHECK(write(peer, length, sizeof(length)) == (ssize_t)sizeof(length));
            break;
        }
        case PEER_RESET:
            return 1;
        }
        if (byte_count != 0)
            CHECK(write(peer, frame, byte_count) == (ssize_t)byte_count);
        CHECK(close(peer) == 0);
    }

    CHECK(fcntl(input, F_SETFL, O_NONBLOCK) == 0);
    *slot = input;
    return 0;
}

static int expected_code(enum input_kind kind)
{
    switch (kind) {
    case FULL_FRAME: return 2;
    case EOF_BEFORE_HEADER: return 124;
    case EOF_AFTER_HEADER_BYTE: return 101;
    case EOF_AFTER_TWO_PAYLOAD_BYTES: return 102;
    case EMPTY_FRAME: return 126;
    case OVERSIZED_FRAME: return 127;
    case PEER_RESET: return ECONNRESET;
    }
    return -1;
}

static int check_case(int affected_slot, enum input_kind kind)
{
    int32_t slots[4];
    int original_fds[4];
    int expected = 0;
    for (int i = 0; i < 4; ++i) {
        enum input_kind input_kind = i == affected_slot ? kind : FULL_FRAME;
        CHECK(make_input(input_kind, &slots[i]) == 0);
        original_fds[i] = slots[i];
        expected = expected * 128 + expected_code(input_kind);
    }

    int monitor = -1;
    if (kind == PEER_RESET) {
        monitor = dup(slots[affected_slot]);
        CHECK(monitor >= 0);
    }
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    struct exact_regions_result out = {0};
    int status = exact_regions(&slots[0], &slots[1], &slots[2], &slots[3], &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == EXACT_REGIONS_OK && out.value == expected);
    CHECK(!out.detail && !out.cleanup);
    if (monitor >= 0) {
        /* A second read after this TCP reset gives EOF. Replay scripts it
         * separately because one transfer error need not end every stream. */
        unsigned char byte;
        CHECK(read(monitor, &byte, 1) == 0);
        CHECK(close(monitor) == 0);
    }
    for (int i = 0; i < 4; ++i) {
        CHECK(slots[i] == -1);
        CHECK(closed_fd(original_fds[i]));
    }
    return 0;
}

/* All readers park before the first byte. Reverse script order must
 * neither reorder the four wakes nor move a failure to another row. */
static int check_replay(int affected, int prefix)
{
    struct exact_regions_replay_plan p = {0}, previous;
    struct exact_regions_replay_result out = {0};
    int expected = 0;
    for (int i = 0; i < 4; ++i)
        expected = expected * 128 + (i == affected ? EIO + prefix : 2);
    for (int slot = 3; slot >= 0; --slot) {
        if (slot != affected || prefix)
            p.events[p.count++] = (struct exact_regions_replay_event){1, slot, EXACT_REGIONS_REPLAY_READ, 0};
    }
    for (int slot = 3; slot >= 0; --slot) {
        if (slot == affected) {
            p.events[p.count++] = (struct exact_regions_replay_event){2, slot, EXACT_REGIONS_REPLAY_READ_ERROR, EIO};
        } else {
            for (unsigned j = 1; j < sizeof(frame); ++j)
                p.events[p.count++] = (struct exact_regions_replay_event){2, slot, EXACT_REGIONS_REPLAY_READ, frame[j]};
        }
    }
    for (int run = 0; run < 2; ++run) {
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = exact_regions_replay(&p, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        CHECK(status == EXACT_REGIONS_REPLAY_OK && out.value == expected && !out.detail && !out.cleanup);
        CHECK(p.elapsed_ms == 2 && p.closed == 15 && p.consumed == (UINT64_C(1) << p.count) - 1);
        int wakes = 0;
        for (int i = 0; i < p.steps && wakes < 4; ++i) {
            if (p.trace[i].at_ms < 2) continue;
            CHECK(p.trace[i].task == wakes + 1);
            ++wakes;
        }
        CHECK(wakes == 4);
        if (run == 0) previous = p;
        else CHECK(p.steps == previous.steps &&
                   memcmp(p.trace, previous.trace, (size_t)p.steps * sizeof(*p.trace)) == 0);
    }
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(check_case(0, FULL_FRAME) == 0);
    for (int slot = 0; slot < 4; ++slot) {
        CHECK(check_case(slot, EOF_BEFORE_HEADER) == 0);
        CHECK(check_case(slot, EOF_AFTER_HEADER_BYTE) == 0);
        CHECK(check_case(slot, EOF_AFTER_TWO_PAYLOAD_BYTES) == 0);
        CHECK(check_case(slot, EMPTY_FRAME) == 0);
        CHECK(check_case(slot, OVERSIZED_FRAME) == 0);
        CHECK(check_case(slot, PEER_RESET) == 0);
        CHECK(check_replay(slot, 0) == 0);
        CHECK(check_replay(slot, 1) == 0);
    }
    return 0;
}
