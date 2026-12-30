#include "scalar_export.h"
#include <errno.h>
#include <stddef.h>
#define READ SCRIPT_REPLAY_READ
#define END SCRIPT_REPLAY_EOF
#define WRITE SCRIPT_REPLAY_WRITE
#define READ_ERROR SCRIPT_REPLAY_READ_ERROR
#define WRITE_ERROR SCRIPT_REPLAY_WRITE_ERROR
#define EVENT(a,b,c,d) ((struct script_replay_event){a,b,c,d})
#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)

int main(void) {
    struct script_replay_plan p = {0};
    struct script_replay_result out = {77, 0, 0};
    CHECK(script_replay(1, NULL, &out) == SCRIPT_REPLAY_INVALID && out.value == 77);
    CHECK(script_replay(1, &p, NULL) == SCRIPT_REPLAY_INVALID);
    CHECK(script_replay(1, &p, (void *)&p.trace[1]) == SCRIPT_REPLAY_INVALID);
    CHECK(script_replay(1, &p, &out) == SCRIPT_REPLAY_DEADLOCK && p.closed == 3);
    for (int count = -1; count <= 65; count += 66) {
        p.count = count;
        CHECK(script_replay(1, &p, &out) == SCRIPT_REPLAY_INVALID && !p.steps && !p.closed);
    }
    const struct script_replay_event bad[] = {
        {1,0,READ,0}, {2,-1,READ,0}, {2,2,WRITE,0}, {2,64,WRITE,0},
        {2,0,0,0}, {2,0,WRITE,0}, {2,1,READ,0}, {2,0,END,1},
        {2,0,READ,-1}, {2,0,READ,256},
        {2,0,READ_ERROR,0}, {2,0,READ_ERROR,-EIO},
        {2,0,READ_ERROR,EINTR}, {2,0,READ_ERROR,EAGAIN},
        {2,1,READ_ERROR,EIO}, {2,0,WRITE_ERROR,EIO},
        {2,1,WRITE_ERROR,0}, {2,1,WRITE_ERROR,-EIO},
        {2,1,WRITE_ERROR,EINTR}, {2,1,WRITE_ERROR,EWOULDBLOCK},
        {2,0,99,0}
    };
    p.events[0] = EVENT(2,0,READ,1);
    p.count = 2;
    for (size_t i = 0; i < sizeof bad / sizeof *bad; ++i) {
        p.events[1] = bad[i];
        CHECK(script_replay(2, &p, &out) == SCRIPT_REPLAY_INVALID && out.detail == 1);
        CHECK(!p.steps && !p.consumed && !p.elapsed_ms && !p.closed);
    }
    p.events[0] = EVENT(-1,0,END,0);
    p.count = 1;
    CHECK(script_replay(1, &p, &out) == SCRIPT_REPLAY_INVALID && !p.steps);
    p.events[0] = EVENT(3,0,END,0);
    CHECK(!script_replay(1, &p, &out) && out.value == -1 && p.consumed == 1 && p.elapsed_ms == 3);
    p.count = 2;
    p.events[1] = EVENT(5,0,READ,2);
    CHECK(script_replay(1, &p, &out) == SCRIPT_REPLAY_INVALID && !p.steps);
    p.events[0] = EVENT(3,0,READ,1);
    p.events[1] = EVENT(5,0,END,0);
    CHECK(script_replay(2, &p, &out) == SCRIPT_REPLAY_SHORT && out.detail == 1 && p.closed == 3);
    p.events[0] = EVENT(3,0,END,0);
    p.events[1] = EVENT(5,0,READ_ERROR,EIO);
    CHECK(script_replay(2, &p, &out) == SCRIPT_REPLAY_INVALID && out.detail == 1);
    p.count = 4;
    p.events[0] = EVENT(3,0,READ,1);
    p.events[1] = EVENT(4,1,WRITE,1);
    p.events[2] = EVENT(5,0,READ,2);
    p.events[3] = EVENT(7,1,WRITE,3);
    CHECK(script_replay(2, &p, &out) == SCRIPT_REPLAY_INVALID && out.detail == 3);
    CHECK(p.consumed == 7 && p.closed == 3 && p.elapsed_ms == 7 && !out.value);
    p.events[3].byte = 2;
    CHECK(!script_replay(2, &p, &out) && out.value == 258 && p.consumed == 15 && p.elapsed_ms == 7);
    p.count = 1;
    p.events[0] = EVENT(0,0,READ_ERROR,EBADF);
    CHECK(script_replay(1, &p, &out) == SCRIPT_REPLAY_LOST && out.detail == EBADF &&
          p.consumed == 1 && p.closed == 2);
    p.count = 2;
    p.events[0] = EVENT(0,0,READ,0x41);
    p.events[1] = EVENT(0,1,WRITE_ERROR,512);
    CHECK(script_replay(1, &p, &out) == SCRIPT_REPLAY_IO && out.detail == 512 &&
          p.consumed == 3 && p.closed == 3);
    /* The last event is addressable even with 62 unused read bytes. */
    p.events[0] = EVENT(3,0,READ,1);
    for (int i = 1; i < 63; ++i) p.events[i] = EVENT(4,0,READ,255);
    p.events[63] = EVENT(8,1,WRITE,1);
    p.count = 64;
    CHECK(!script_replay(1, &p, &out) && out.value == 1 && p.elapsed_ms == 8);
    CHECK(p.consumed == ((UINT64_C(1) << 63) | 1));
    return 0;
}
