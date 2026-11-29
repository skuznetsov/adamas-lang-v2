#include <inttypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

enum {
    FRAME_OK = 0,
    FRAME_TRUNCATED_HEADER = 1,
    FRAME_TRUNCATED_PAYLOAD = 2,
    FRAME_INVALID_ARGUMENT = 3,
};

struct decoded_frame {
    uint32_t kind;
    uint32_t payload_size;
};

_Static_assert(sizeof(struct decoded_frame) == 8, "decoded frame size");
_Static_assert(_Alignof(struct decoded_frame) == 4, "decoded frame alignment");
_Static_assert(offsetof(struct decoded_frame, kind) == 0, "kind offset");
_Static_assert(offsetof(struct decoded_frame, payload_size) == 4, "payload size offset");

extern int32_t adamas_decode_frame(const uint8_t *, uint64_t, struct decoded_frame *);

static const struct decoded_frame sentinel = {UINT32_C(0xdeadbeef), UINT32_C(0xfeedface)};

static bool check_decode(const char *name, const uint8_t *bytes, uint64_t size,
                         int32_t expected_status, struct decoded_frame expected)
{
    const uint32_t guard = UINT32_C(0xf00dbabe);
    struct {
        uint32_t before;
        struct decoded_frame output;
        uint32_t after;
    } result = {guard, sentinel, guard};
    int32_t status = adamas_decode_frame(bytes, size, &result.output);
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

int main(void)
{
    _Alignas(2) static const uint8_t input[] = {0x00, 0x81, 0x42, 0x00, 0x03, 0xaa, 0xbb, 0xcc};
    static const uint8_t empty[] = {0x00, 0x07, 0x00, 0x00};
    static const uint8_t one_byte_short[] = {0x00, 0x07, 0x00, 0x01};
    static const uint8_t bad_length[14] = {0x00, 0x07, 0x05, 0xdc};
    const uint8_t *unaligned = input + 1;

    bool ok = check_decode("unaligned big-endian frame", unaligned, sizeof(input) - 1,
                           FRAME_OK, (struct decoded_frame){0x8142, 3});
    ok &= check_decode("empty payload", empty, sizeof(empty),
                       FRAME_OK, (struct decoded_frame){7, 0});
    for (uint64_t size = 0; size < 4; ++size) {
        ok &= check_decode("truncated header", unaligned, size, FRAME_TRUNCATED_HEADER, sentinel);
    }
    ok &= check_decode("1 declared, 0 available", one_byte_short, sizeof(one_byte_short),
                       FRAME_TRUNCATED_PAYLOAD, sentinel);
    ok &= check_decode("1500 declared, 10 available", bad_length, sizeof(bad_length),
                       FRAME_TRUNCATED_PAYLOAD, sentinel);
    ok &= check_decode("null input", NULL, 0, FRAME_INVALID_ARGUMENT, sentinel);
    if (adamas_decode_frame(empty, sizeof(empty), NULL) != FRAME_INVALID_ARGUMENT) {
        fputs("null output: unexpected status\n", stderr);
        ok = false;
    }
    return ok ? 0 : 1;
}
