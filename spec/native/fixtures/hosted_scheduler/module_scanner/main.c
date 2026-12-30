#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include "replay_export.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t heap_observed_allocations(void);
extern uint64_t heap_observed_releases(void);

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "module_scanner:%d: %s\n", __LINE__, #e); _exit(1); } } while (0)

static void check_case(const unsigned char *bytes, int32_t length, int32_t marker, int32_t expected)
{
    int fds[2];
    int32_t slot;
    struct module_scanner_result out = {0};
    CHECK(pipe(fds) == 0 && fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(write(fds[1], bytes, (size_t)length) == length && close(fds[1]) == 0);
    slot = fds[0];

    uint64_t allocations = heap_observed_allocations();
    uint64_t releases = heap_observed_releases();
    int status = module_scanner(&slot, marker, &out);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == MODULE_SCANNER_OK && slot == -1);
    CHECK(out.value == expected && out.detail == 0 && out.cleanup == 0);

    struct module_scanner_replay_plan plan = {0};
    struct module_scanner_replay_result replay = {0};
    plan.count = length + 1;
    for (int32_t i = 0; i < length; ++i)
        plan.events[i] = (struct module_scanner_replay_event){0, 0, MODULE_SCANNER_REPLAY_READ, (int32_t)bytes[i]};
    plan.events[length] = (struct module_scanner_replay_event){0, 0, MODULE_SCANNER_REPLAY_EOF, 0};

    allocations = heap_observed_allocations();
    releases = heap_observed_releases();
    status = module_scanner_replay(marker, &plan, &replay);
    CHECK(heap_observed_allocations() == allocations && heap_observed_releases() == releases);
    CHECK(status == MODULE_SCANNER_REPLAY_OK && replay.value == expected);
    CHECK(replay.detail == 0 && replay.cleanup == 0);
    uint64_t expected_consumed = length == 0 ? UINT64_C(1) : ((UINT64_C(1) << length) - 1);
    if (plan.consumed != expected_consumed || plan.closed != UINT64_C(1)) {
        fprintf(stderr, "replay plan length=%d consumed=%llu closed=%llu\n", length,
                (unsigned long long)plan.consumed, (unsigned long long)plan.closed);
        _exit(1);
    }
}

int main(void)
{
    alarm(10);
    static const unsigned char crlf[] = {'#', 'a', 0xc3, 0xa9, '\r', '\n', 'z'};
    static const unsigned char lf[] = {'x', '#', 'a', '\n', 'z'};
    static const unsigned char eof[] = {'x', '#', 'a', 'b'};
    static const unsigned char bare_cr[] = {'#', 'a', '\r'};
    static const unsigned char nul[] = {'x', '#', 'a', 0x00, 'z'};
    static const unsigned char no_marker[] = {'x', '#', '\n'};
    static const unsigned char empty[] = {0};

    check_case(crlf, 7, 0, 5);       /* CR is comment data; report the LF byte offset. */
    check_case(lf, 5, 1, 3);         /* A lone LF is excluded from the comment span. */
    check_case(eof, 4, 1, 4);        /* EOF ends the comment at the byte length. */
    check_case(bare_cr, 3, 0, 3);    /* Bare CR is content through EOF. */
    check_case(nul, 5, 1, 3);        /* NUL stops comment scanning at its invalid-byte offset. */
    check_case(no_marker, 3, 0, -1);
    check_case(empty, 0, 0, -1);
    check_case(eof, 4, -1, -1);
    check_case(eof, 4, INT32_MAX, -1);
    /* Lexer controls */
    return 0;
}
