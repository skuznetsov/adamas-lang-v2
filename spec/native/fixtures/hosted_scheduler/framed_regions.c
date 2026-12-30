#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "framed_regions:%d: %s\n", __LINE__, #e); return 1; } } while (0)

static int check_streams(void)
{
    int streams[4][2];
    /* A one-sample frame is immediately followed by another frame.
     * Cross the 256-byte buffer boundary during the three high samples. */
    unsigned char north[3 + 2 + 257] = {0, 1, 199, 1, 1};
    north[sizeof(north) - 3] = north[sizeof(north) - 2] = north[sizeof(north) - 1] = 200;
    const unsigned char east[] = {0, 1, 199, 0, 1, 252};
    const unsigned char south[] = {0, 1, 199, 0, 5, 200, 200, 200, 0, 0};
    const unsigned char west[] = {0, 1, 199, 0, 2, 1};
    const unsigned char *bytes[] = {north, east, south, west};
    const size_t sizes[] = {sizeof(north), sizeof(east), sizeof(south), sizeof(west)};
    for (int i = 0; i < 4; ++i) {
        CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, streams[i]) == 0);
        CHECK(fcntl(streams[i][0], F_SETFL, O_NONBLOCK) == 0);
        CHECK(write(streams[i][1], bytes[i], sizes[i]) == (ssize_t)sizes[i]);
        CHECK(close(streams[i][1]) == 0);
    }
    for (int frame = 0; frame < 2; ++frame) {
        int32_t fds[4];
        for (int i = 0; i < 4; ++i) CHECK((fds[i] = dup(streams[i][0])) >= 0);
        struct framed_regions_result out = {0};
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = framed_regions(&fds[0], &fds[1], &fds[2], &fds[3], &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        CHECK(status == FRAMED_REGIONS_OK && !out.detail && !out.cleanup);
        CHECK(out.value == (frame == 0 ? 0 : ((3 * 128 + 120) * 128 + 2) * 128 + 124));
        for (int i = 0; i < 4; ++i) CHECK(fds[i] == -1);
    }
    for (int i = 0; i < 4; ++i) CHECK(close(streams[i][0]) == 0);
    return 0;
}

static int check_split_headers(void)
{
    struct framed_regions_replay_plan plan = {0};
    struct framed_regions_replay_result out = {0};
    /* The suffix is ready at the same instant as the payload. Feeding it
     * to the first scanner would change the ordered report. */
    for (int i = 0; i < 4; ++i)
        plan.events[plan.count++] = (struct framed_regions_replay_event){0, i, FRAMED_REGIONS_REPLAY_READ, 0};
    for (int i = 0; i < 4; ++i)
        plan.events[plan.count++] = (struct framed_regions_replay_event){2, i, FRAMED_REGIONS_REPLAY_READ, 1};
    for (int i = 0; i < 4; ++i)
        plan.events[plan.count++] = (struct framed_regions_replay_event){3, i, FRAMED_REGIONS_REPLAY_READ, 199};
    for (int i = 0; i < 3; ++i)
        plan.events[plan.count++] = (struct framed_regions_replay_event){3, 0, FRAMED_REGIONS_REPLAY_READ, 200};
    plan.events[plan.count++] = (struct framed_regions_replay_event){3, 1, FRAMED_REGIONS_REPLAY_READ, 252};
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = framed_regions_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == FRAMED_REGIONS_REPLAY_OK && !out.value && !out.detail && !out.cleanup);
    CHECK(plan.elapsed_ms == 3 && plan.consumed == 0xfff && plan.closed == 15);
    return 0;
}

/* The legacy two-byte header read reports SHORT at run level. In contrast,
 * clean EOF or a short payload reaches the worker's typed EarlyEof arm. */
static int check_early_end(int affected, int length)
{
    const unsigned char frame[] = {0, 5, 200, 200, 200, 0, 0};
    struct framed_regions_replay_plan plan = {0};
    struct framed_regions_replay_result out = {0};
    int expected = 0;
    for (int slot = 0; slot < 4; ++slot) {
        int count = slot == affected ? length : 7;
        expected = expected * 128 + (slot == affected ? 124 : 2);
        for (int i = 0; i < count; ++i)
            plan.events[plan.count++] = (struct framed_regions_replay_event){0, slot, FRAMED_REGIONS_REPLAY_READ, frame[i]};
        plan.events[plan.count++] = (struct framed_regions_replay_event){0, slot, FRAMED_REGIONS_REPLAY_EOF, 0};
    }
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    int status = framed_regions_replay(&plan, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(plan.closed == 15 && !plan.elapsed_ms && !out.cleanup);
    if (length == 1) {
        CHECK(status == FRAMED_REGIONS_REPLAY_SHORT && out.detail == 1);
    } else {
        CHECK(status == FRAMED_REGIONS_REPLAY_OK && out.value == expected && !out.detail);
    }
    return 0;
}

int main(void)
{
    for (int slot = 0; slot < 4; ++slot) {
        CHECK(!check_early_end(slot, 0));
        CHECK(!check_early_end(slot, 1));
        CHECK(!check_early_end(slot, 4));
    }
    return check_streams() || check_split_headers();
}
