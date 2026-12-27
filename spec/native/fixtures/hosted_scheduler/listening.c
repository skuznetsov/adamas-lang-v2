#include "scalar_export.h"
#include "replay_export.h"
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "listening:%d: %s\n", __LINE__, #test); \
        return __LINE__; \
    } \
} while (0)

static int check_native(void)
{
    struct listening_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = listening(0, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == LISTENING_OK && out.value == 12345 && !out.detail && !out.cleanup);
    return 0;
}

static int check_replay(void)
{
    struct listening_replay_plan plan = {0};
    struct listening_replay_result out = {0};
    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = listening_replay(1, &plan, &out);
    CHECK(heap_observed_allocations() == allocations);
    CHECK(heap_observed_releases() == releases);
    CHECK(status == LISTENING_REPLAY_OK && out.value == 4 && !out.detail && !out.cleanup);
    /* One tick opens the gate. The 7 ms and 4 ms waits add two and one. */
    CHECK(plan.elapsed_ms == 14);
    CHECK(plan.steps > 0 && plan.steps <= LISTENING_REPLAY_MAX_STEPS);
    return 0;
}

int main(void)
{
    alarm(10);
    CHECK(!check_native());
    CHECK(!check_replay());
    return 0;
}
