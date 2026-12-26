#include "scalar_export.h"

#include <cstddef>
#include <cstdint>
#include <type_traits>

static_assert(sizeof(struct decoded_frame) == 8);
static_assert(alignof(struct decoded_frame) == 4);
static_assert(offsetof(struct decoded_frame, kind) == 0);
static_assert(offsetof(struct decoded_frame, payload_size) == 4);
static_assert(FRAME_OK == 0);
static_assert(FRAME_TRUNCATED_HEADER == 1);
static_assert(FRAME_TRUNCATED_PAYLOAD == 2);
static_assert(FRAME_INVALID_ARGUMENT == 3);
static_assert(std::is_same_v<decltype(&adamas_decode_frame),
                             int32_t (*)(const uint8_t *, uint64_t,
                                         struct decoded_frame *)>);

int main()
{
    const uint8_t bytes[] = {0x00, 0x81, 0x42, 0x00, 0x01, 0xaa};
    const uint8_t *unaligned = bytes + 1;
    const struct decoded_frame sentinel = {
        UINT32_C(0xdeadbeef), UINT32_C(0xfeedface)
    };
    struct decoded_frame output = sentinel;
    if (adamas_decode_frame(unaligned, sizeof(bytes) - 1, &output) != FRAME_OK ||
        output.kind != UINT32_C(0x8142) || output.payload_size != UINT32_C(1)) {
        return 1;
    }
    const uint8_t partial[] = {0x00, 0x07, 0x00, 0x01};
    for (uint64_t size = 3; size <= 4; ++size) {
        output = sentinel;
        const int32_t expected = size == 3 ? FRAME_TRUNCATED_HEADER : FRAME_TRUNCATED_PAYLOAD;
        if (adamas_decode_frame(partial, size, &output) != expected ||
            output.kind != sentinel.kind || output.payload_size != sentinel.payload_size) {
            return 1;
        }
    }
    output = sentinel;
    if (adamas_decode_frame(nullptr, 0, &output) != FRAME_INVALID_ARGUMENT ||
        output.kind != sentinel.kind || output.payload_size != sentinel.payload_size) {
        return 1;
    }
    return 0;
}
