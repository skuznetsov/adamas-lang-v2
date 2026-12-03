#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int32_t probe_variant_tag(int32_t initial, int32_t *observed);

int32_t observe_variant_tag(int32_t *slot) {
  const int32_t before = *slot;
#if WRITE_VARIANT_TAG
  *slot = before == 1 ? 2 : 1;
#endif
  return before;
}

static int check_tag(int32_t initial, int32_t expected) {
  int32_t observed = 0;
  const int32_t result = probe_variant_tag(initial, &observed);
  if (result == expected && observed == initial) {
    return 1;
  }
  fprintf(stderr,
          "tag %" PRId32 ": expected result %" PRId32 ", got %" PRId32
          ", observer read %" PRId32 "\n",
          initial, expected, result, observed);
  return 0;
}

int main(void) {
#if WRITE_VARIANT_TAG
  return check_tag(1, 10) && check_tag(2, 1) ? EXIT_SUCCESS : EXIT_FAILURE;
#else
  return check_tag(1, 1) && check_tag(2, 10) ? EXIT_SUCCESS : EXIT_FAILURE;
#endif
}
