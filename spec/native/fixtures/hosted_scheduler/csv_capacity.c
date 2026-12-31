#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "csv_capacity:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)
#define CAPACITY 16384

static void check_native(int n)
{
    /* The first read can include the header and a prefix of the quoted
     * row. Its raw length is n, including a doubled quote and CRLF. */
    char bytes[CAPACITY + 16];
    memcpy(bytes, "h\n\"A\"\"\r\n", 8);
    memset(bytes + 8, 'x', (size_t)n - 8);
    memcpy(bytes + n, "Z\"\r\nz\n", 6);
    int p[2], room = 65536;
    CHECK(!socketpair(AF_UNIX, SOCK_STREAM, 0, p));
    CHECK(!setsockopt(p[1], SOL_SOCKET, SO_SNDBUF, &room, sizeof(room)));
    CHECK(!setsockopt(p[0], SOL_SOCKET, SO_RCVBUF, &room, sizeof(room)));
    CHECK(!fcntl(p[0], F_SETFL, O_NONBLOCK) && !fcntl(p[1], F_SETFL, O_NONBLOCK));
    CHECK(write(p[1], bytes, (size_t)n + 6) == n + 6 && !close(p[1]));
    struct csv_capacity_result out = {0};
    uint64_t a = heap_observed_allocations(), b = heap_observed_releases();
    int status = csv_capacity(&p[0], 0, 0, &out);
    CHECK(heap_observed_allocations() == a && heap_observed_releases() == b);
    CHECK(status == CSV_CAPACITY_OK && p[0] == -1 && !out.detail && !out.cleanup);
    int expected = n > CAPACITY ? -CAPACITY : (n - 3) * 1000 + 'Z' + 100;
    if (out.value != expected) fprintf(stderr, "%d: %d != %d\n", n, out.value, expected);
    CHECK(out.value == expected);
}

static void check_pool(int before, int after, int detail)
{
    struct csv_capacity_replay_plan p = {0};
    struct csv_capacity_replay_result out = {0};
    p.events[p.count++] = (struct csv_capacity_replay_event){0, 0, CSV_CAPACITY_REPLAY_EOF, 0};
    int status = csv_capacity_replay(before, after, &p, &out);
    CHECK(status == (detail ? CSV_CAPACITY_REPLAY_LIMIT : CSV_CAPACITY_REPLAY_OK));
    CHECK(!out.value && out.detail == detail && !out.cleanup);
    CHECK(p.closed == 1 && p.consumed == (uint64_t)!detail);
}

int main(void)
{
    alarm(10);
    check_native(CAPACITY - 1);
    check_native(CAPACITY);
    check_native(CAPACITY + 1);
    int words = (CAPACITY + 3) / 4;
    int free_words = 4096 - words;
    if (free_words <= 63) {
        check_pool(free_words, 0, 0);
        check_pool(0, free_words, 0);
        check_pool(free_words + 1, 0, words);
        check_pool(0, free_words + 1, free_words + 1);
    }
    return 0;
}
