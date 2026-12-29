/* /dev/null is pollable but rejects EPOLL_CTL_ADD with EPERM. A fallback
 * must remain in force for this run and still return real readiness. */
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);
extern uint64_t heap_observed_host_calls(void);

int main(void)
{
    alarm(10);
    int fd = open("/dev/null", O_NONBLOCK | O_RDONLY);
    if (fd < 0) return 1;
    int32_t slot = fd;
    struct reactor_file_profile_result out;
    uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
    uint64_t calls = heap_observed_host_calls();
    if (reactor_file_profile(&slot, &out) || slot != -1 || out.value != 3 || out.detail || out.cleanup) return 2;
    if (heap_observed_allocations() != allocations || heap_observed_releases() != releases ||
        heap_observed_host_calls() != calls) return 3;
    struct reactor_file_profile_counters *m = &out.metrics;
    if (m->reactor_creates != 1 || m->reactor_updates != 1 || m->reactor_closes != 1 ||
        m->reactor_fallbacks != 1 || m->reactor_waits || m->reactor_events) return 4;
    if (m->poll_calls != 3 || m->admission_polls != 1 || m->closes != 1) return 5;
    uint64_t immediate = m->poll_calls - m->blocking_polls;
    /* Keep the listener's immediate fallback path non-vacuous. */
    if (!immediate || !m->nonblocking_slots || m->nonblocking_signals != immediate || m->nonblocking_active != immediate ||
        m->nonblocking_progress != immediate || m->nonblocking_useful != immediate ||
        m->nonblocking_dormant || m->nonblocking_errors || m->nonblocking_interrupts) return 6;
    return fcntl(fd, F_GETFD) != -1 || errno != EBADF;
}
