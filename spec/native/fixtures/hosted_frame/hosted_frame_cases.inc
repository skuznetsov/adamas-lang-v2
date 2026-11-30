/* Shared ten-case C boundary corpus for the Crystal reference and product CLI. */
FRAME_CASE("unaligned big-endian frame", unaligned, sizeof(input) - 1,
           FRAME_OK, UINT32_C(0x8142), UINT32_C(3))
FRAME_CASE("empty payload", empty, sizeof(empty),
           FRAME_OK, UINT32_C(7), UINT32_C(0))
FRAME_CASE("truncated header size 0", unaligned, 0,
           FRAME_TRUNCATED_HEADER, sentinel.kind, sentinel.payload_size)
FRAME_CASE("truncated header size 1", unaligned, 1,
           FRAME_TRUNCATED_HEADER, sentinel.kind, sentinel.payload_size)
FRAME_CASE("truncated header size 2", unaligned, 2,
           FRAME_TRUNCATED_HEADER, sentinel.kind, sentinel.payload_size)
FRAME_CASE("truncated header size 3", unaligned, 3,
           FRAME_TRUNCATED_HEADER, sentinel.kind, sentinel.payload_size)
FRAME_CASE("1 declared, 0 available", one_byte_short, sizeof(one_byte_short),
           FRAME_TRUNCATED_PAYLOAD, sentinel.kind, sentinel.payload_size)
FRAME_CASE("1500 declared, 10 available", bad_length, sizeof(bad_length),
           FRAME_TRUNCATED_PAYLOAD, sentinel.kind, sentinel.payload_size)
FRAME_CASE("null input", NULL, 0,
           FRAME_INVALID_ARGUMENT, sentinel.kind, sentinel.payload_size)
FRAME_NULL_OUTPUT_CASE("null output", empty, sizeof(empty))
