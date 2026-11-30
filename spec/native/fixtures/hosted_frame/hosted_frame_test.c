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

    bool ok = true;
#define FRAME_CASE(name, bytes, size, status, kind, payload_size)                  \
    ok &= check_decode(name, bytes, size, status, (struct decoded_frame){kind, payload_size});
#define FRAME_NULL_OUTPUT_CASE(name, bytes, size)                                  \
    do {                                                                            \
        if (adamas_decode_frame(bytes, size, NULL) != FRAME_INVALID_ARGUMENT) {     \
            fprintf(stderr, "%s: unexpected status\n", name);                    \
            ok = false;                                                            \
        }                                                                           \
    } while (0);
#include "hosted_frame_cases.inc"
#undef FRAME_NULL_OUTPUT_CASE
#undef FRAME_CASE
    return ok ? 0 : 1;
}
