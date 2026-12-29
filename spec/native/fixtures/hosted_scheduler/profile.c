#define ADAMAS_PROFILE_STDIO 1
#include "scalar_export.h"
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);
#define CHECK(test) do { if (!(test)) { fprintf(stderr, "profile:%d: %s\n", __LINE__, #test); return 1; } } while (0)

int main(void)
{
    struct meter_profile_result out;
    memset(&out, 0xff, sizeof(out));
    struct meter_profile_counters *m = &out.metrics;
    int32_t invalid = -1;
    int32_t *overlap = (int32_t *)&m->site_hits[METER_PROFILE_SITES - 1];
    CHECK(meter_profile(&invalid, overlap, &out) == METER_PROFILE_INVALID);
    CHECK(m->site_hits[METER_PROFILE_SITES - 1] == UINT64_MAX && m->dispatches == UINT64_MAX);
    CHECK(meter_profile(&invalid, &invalid, NULL) == METER_PROFILE_INVALID);
    CHECK(meter_profile(&invalid, &invalid, &out) == METER_PROFILE_INVALID);
    CHECK(!m->dispatches && !m->admission_polls && !m->closes && !m->saturated);

    alarm(10);
    for (int run = 0; run < 2; ++run) {
        int p[2];
        CHECK(!pipe(p));
        CHECK(!fcntl(p[0], F_SETFL, O_NONBLOCK) && !fcntl(p[1], F_SETFL, O_NONBLOCK));
        int32_t input = p[0], output = p[1];
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = meter_profile(&input, &output, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        CHECK(status == METER_PROFILE_OK && out.value == 243 && !out.detail && !out.cleanup);
        CHECK(input == -1 && output == -1);
        CHECK(m->spawned == 1 && m->completed == 2 && !m->cancelled && m->peak_ready == 2);
        CHECK(m->read_calls == 2 && m->read_bytes == 1 && m->read_retries == 1 && !m->read_eof);
        CHECK(m->write_calls == 1 && m->write_bytes == 1 && m->closes == 2);
        CHECK(m->admission_polls == 1 && m->poll_calls && m->poll_slots == 2 * m->poll_calls);
        CHECK(m->reactor_creates == 1 && m->reactor_closes == 1 && !m->reactor_fallbacks);
        CHECK(m->reactor_updates == 2 && m->reactor_waits == m->poll_calls && m->reactor_events == 1);
        CHECK(m->dispatches == m->enqueues && m->root_dispatches && m->root_dispatches < m->dispatches);
        CHECK(m->run_bytes && m->run_bytes <= 65536 && !m->saturated);
        uint64_t visits = 0, reads = 0;
        for (int i = 0; i < METER_PROFILE_SITES; ++i) {
            visits += m->site_hits[i];
            if (meter_profile_lines[i] == 4) reads += m->site_hits[i];
        }
        CHECK(visits == m->dispatches && reads);
    }
    /* An immediately completed transfer never needs a watch list. */
    int ready[2];
    CHECK(!pipe(ready));
    CHECK(!fcntl(ready[0], F_SETFL, O_NONBLOCK) && !fcntl(ready[1], F_SETFL, O_NONBLOCK));
    CHECK(write(ready[1], "A", 1) == 1);
    int32_t source = ready[0], dest = ready[1];
    /* The worker closes its input before the write, so keep a reader alive. */
    int held = dup(source);
    CHECK(held >= 0);
    CHECK(meter_profile(&source, &dest, &out) == METER_PROFILE_OK && out.value == 66);
    CHECK(m->read_calls == 1 && m->read_bytes == 1 && !m->read_retries && m->write_calls == 1);
    CHECK(!m->poll_slots && !m->poll_calls && m->admission_polls == 1 && m->closes == 2);
    CHECK(!m->reactor_creates && !m->reactor_waits && !m->reactor_closes);
    CHECK(!close(held));

    /* A ready EOF completes without a retry. Use separate pipes so that
       writing a byte cannot make input readable. */
    int empty[2], sink[2];
    CHECK(!pipe(empty) && !pipe(sink) && !close(empty[1]));
    CHECK(!fcntl(empty[0], F_SETFL, O_NONBLOCK) && !fcntl(sink[1], F_SETFL, O_NONBLOCK));
    int32_t input = empty[0], output = sink[1];
    CHECK(meter_profile(&input, &output, &out) == METER_PROFILE_OK && out.value == 0);
    CHECK(m->read_eof == 1 && m->read_calls == 1 && !m->read_retries && !m->read_bytes);
    CHECK(!m->poll_calls && !m->poll_slots && m->admission_polls == 1 && m->closes == 2);
    CHECK(!close(sink[0]));
    CHECK(meter_profile_write_json(NULL, &out) < 0);
    return 0;
}
