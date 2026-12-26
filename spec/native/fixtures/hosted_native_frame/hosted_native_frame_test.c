#include "scalar_export.h"

#include <inttypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>

_Static_assert(sizeof(struct decoded_frame) == 8, "decoded frame size");
_Static_assert(_Alignof(struct decoded_frame) == 4, "decoded frame alignment");
_Static_assert(offsetof(struct decoded_frame, kind) == 0, "kind offset");
_Static_assert(offsetof(struct decoded_frame, payload_size) == 4, "payload size offset");
_Static_assert(FRAME_OK == 0, "FRAME_OK value");
_Static_assert(FRAME_TRUNCATED_HEADER == 1, "FRAME_TRUNCATED_HEADER value");
_Static_assert(FRAME_TRUNCATED_PAYLOAD == 2, "FRAME_TRUNCATED_PAYLOAD value");
_Static_assert(FRAME_INVALID_ARGUMENT == 3, "FRAME_INVALID_ARGUMENT value");
_Static_assert(_Generic(&adamas_decode_frame,
                       int32_t (*)(const uint8_t *, uint64_t, struct decoded_frame *): 1,
                       default: 0),
               "expected const byte pointer, extent, output pointer, and int32 status");

static const struct decoded_frame sentinel = {
    UINT32_C(0xdeadbeef), UINT32_C(0xfeedface)
};
_Alignas(2) static const uint8_t input[] = {
    0x00, 0x81, 0x42, 0x00, 0x03, 0xaa, 0xbb, 0xcc
};
static const uint8_t partial_header[] = {0x00, 0x07, 0x00, 0x01};
static const uint8_t empty[] = {0x00, 0x07, 0x00, 0x00};
static const uint8_t one_byte_short[] = {0x00, 0x07, 0x00, 0x01};
static const uint8_t bad_length[14] = {0x00, 0x07, 0x05, 0xdc};

static bool check_decode(const char *name, const uint8_t *bytes, uint64_t size,
                         int32_t expected_status, struct decoded_frame expected)
{
    const uint32_t guard = UINT32_C(0xf00dbabe);
    struct {
        uint32_t before;
        struct decoded_frame output;
        uint32_t after;
    } result = {guard, sentinel, guard};
    const int32_t status = adamas_decode_frame(bytes, size, &result.output);
    if (status == expected_status && result.output.kind == expected.kind &&
        result.output.payload_size == expected.payload_size &&
        result.before == guard && result.after == guard) {
        return true;
    }
    fprintf(stderr, "%s (size %" PRIu64 "): status %" PRId32
                    ", unexpected status, output or guard words\n",
            name, size, status);
    return false;
}

static bool check_null_output(const char *name, const uint8_t *bytes, uint64_t size)
{
    const int32_t status = adamas_decode_frame(bytes, size, NULL);
    if (status == FRAME_INVALID_ARGUMENT) {
        return true;
    }
    fprintf(stderr, "%s: expected status %d, got %" PRId32 "\n",
            name, FRAME_INVALID_ARGUMENT, status);
    return false;
}

static int check_one_byte_threshold(void)
{
    struct decoded_frame output = sentinel;
    const int32_t status = adamas_decode_frame(one_byte_short, sizeof(one_byte_short), &output);
    if (status == FRAME_TRUNCATED_PAYLOAD && output.kind == sentinel.kind &&
        output.payload_size == sentinel.payload_size) {
        return 0;
    }
    fprintf(stderr, "one-byte-short frame: status %" PRId32
                    ", output {0x%08" PRIx32 ", 0x%08" PRIx32 "}\n",
            status, output.kind, output.payload_size);
    return 1;
}

static int check_repeated_stage_replaces_both_fields(void)
{
    struct decoded_frame output = sentinel;
    const int32_t status = adamas_decode_frame(empty, sizeof(empty), &output);
    if (status == FRAME_OK && output.kind == UINT32_C(0x12345678) &&
        output.payload_size == UINT32_C(0x9abcdef0)) {
        return 0;
    }
    fprintf(stderr, "repeated stage: status %" PRId32
                    ", output {0x%08" PRIx32 ", 0x%08" PRIx32 "}\n",
            status, output.kind, output.payload_size);
    return 1;
}

static int check_legacy_header(void)
{
    for (uint64_t size = 3; size <= 4; ++size) {
        struct decoded_frame output = sentinel;
        if (adamas_decode_frame(partial_header, size, &output) != FRAME_OK ||
            output.kind != 7 || output.payload_size != (size == 3 ? 0 : 1)) {
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core) != 0) {
        return 2;
    }
    if (argc == 2 && strcmp(argv[1], "--legacy-header-probe") == 0) {
        return check_legacy_header();
    }
    if (argc == 2 && strcmp(argv[1], "--threshold-probe") == 0) {
        return check_one_byte_threshold();
    }
    if (argc == 2 && strcmp(argv[1], "--stage-replacement-probe") == 0) {
        return check_repeated_stage_replaces_both_fields();
    }
    if (argc != 1) {
        return 2;
    }

    const uint8_t *unaligned = input + 1;
    bool ok = true;
    uint32_t case_count = 0;
#define FRAME_CASE(name, bytes, size, status, kind, payload_size)                         \
    do {                                                                                  \
        ++case_count;                                                                     \
        ok &= check_decode(name, bytes, (uint64_t)(size), status,                         \
                           (struct decoded_frame){kind, payload_size});                   \
    } while (0);
#define FRAME_NULL_OUTPUT_CASE(name, bytes, size)                                         \
    do {                                                                                  \
        ++case_count;                                                                     \
        ok &= check_null_output(name, bytes, (uint64_t)(size));                           \
    } while (0);
#include "../hosted_frame/hosted_frame_cases.inc"
#undef FRAME_NULL_OUTPUT_CASE
#undef FRAME_CASE
    ok &= check_decode("three-byte header", partial_header, 3, FRAME_TRUNCATED_HEADER, sentinel);
    ok &= check_decode("four-byte payload", partial_header, 4, FRAME_TRUNCATED_PAYLOAD, sentinel);
    ok &= check_decode("unrepresentable extent", empty, UINT64_MAX, FRAME_INVALID_ARGUMENT, sentinel);
    if (case_count != UINT32_C(10)) {
        fprintf(stderr, "shared frame case count: expected 10, got %" PRIu32 "\n", case_count);
        ok = false;
    }
    if (!ok) {
        return 1;
    }
    puts("hosted native frame checks passed (13 cases)");
    return 0;
}
