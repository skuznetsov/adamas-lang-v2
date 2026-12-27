#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)

static int check_native(int mode, int32_t expected)
{
    struct settled_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = settled(mode, &out);
    CHECK(status == SETTLED_OK && out.value == expected && !out.detail && !out.cleanup);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    return 0;
}

static int check_replay(int mode, int32_t expected, uint64_t elapsed)
{
    struct settled_replay_plan p = {0};
    struct settled_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = settled_replay(mode, &p, &out);
    CHECK(status == SETTLED_REPLAY_OK && out.value == expected && !out.detail && !out.cleanup);
    CHECK(p.elapsed_ms == elapsed && p.steps > 0);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native(0, 100219130));
    CHECK(!check_native(1, 100219130));
    CHECK(!check_native(2, 100300130));
    CHECK(!check_replay(0, 100219130, 7));
    CHECK(!check_replay(1, 100219130, 15));
    CHECK(!check_replay(2, 100300130, 7));
    return 0;
}
