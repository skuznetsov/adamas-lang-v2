#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);
#define CHECK(test) do { if (!(test)) { fprintf(stderr, "reactor:%d: %s\n", __LINE__, #test); return 1; } } while (0)

int main(void)
{
    alarm(10);
    /* The same pair of numbers can be reused across invocations. A reader
     * must park before each write. No new registration per wake is needed. */
    for (int count = 0; count <= 128; count += 32) {
        int p[2];
        CHECK(!socketpair(AF_UNIX, SOCK_STREAM, 0, p));
        CHECK(!fcntl(p[0], F_SETFL, O_NONBLOCK) && !fcntl(p[1], F_SETFL, O_NONBLOCK));
        int held = dup(p[0]);
        CHECK(held >= 0);
        int32_t input = p[0], output = p[1];
        struct reactor_profile_result out;
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        int status = reactor_profile(&input, &output, count, &out);
        CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
        CHECK(status == REACTOR_PROFILE_OK && out.value == 42 * count && !out.detail && !out.cleanup);
        CHECK(input == -1 && output == -1);
        CHECK(fcntl(p[0], F_GETFD) == -1 && errno == EBADF);
        CHECK(fcntl(p[1], F_GETFD) == -1 && errno == EBADF);
        CHECK(!close(held));
        struct reactor_profile_counters *m = &out.metrics;
        CHECK(m->reactor_creates == (count != 0) && m->reactor_closes == m->reactor_creates);
        CHECK(m->reactor_waits == m->poll_calls && m->reactor_waits >= (unsigned)count);
        /* The parked reader must wake after the write. Bound both the
         * sampling gap and the number of calls in the private loop. */
        CHECK(!m->blocking_polls && m->reactor_waits >= 10u * count && m->reactor_waits <= 32u * count);
        CHECK(m->reactor_events == (unsigned)count && m->read_retries == (unsigned)count);
        CHECK(m->nonblocking_signals == (unsigned)count && !m->nonblocking_dormant);
        CHECK(m->nonblocking_active == (unsigned)count && m->nonblocking_progress == (unsigned)count);
        CHECK(m->nonblocking_useful == (unsigned)count && !m->nonblocking_errors && !m->nonblocking_interrupts);
        CHECK(m->nonblocking_slots == m->poll_slots && m->nonblocking_commits >= 10u * count);
        CHECK(m->nonblocking_commits <= m->nonblocking_validations &&
              m->nonblocking_committed_steps >= 2 * m->nonblocking_commits &&
              m->nonblocking_committed_steps <= 16 * m->nonblocking_commits);
        CHECK(m->reactor_updates == (count ? 2u : 0u) && !m->reactor_fallbacks);
        CHECK(m->read_bytes == (unsigned)count && m->write_bytes == (unsigned)count);
        CHECK(m->admission_polls == 1 && m->closes == 2 && !m->saturated);
    }
    return 0;
}
