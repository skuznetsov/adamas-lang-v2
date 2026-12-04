#include "scalar_export.h"

#include <stddef.h>
#include <stdio.h>

_Static_assert(_Generic(&adamas_union_variant, int32_t (*)(int32_t): 1, default: 0),
               "expected an Int32 scalar C export");

int main(void) {
#ifdef TEST_OVERFLOW
  int32_t result = (adamas_union_variant)(INT32_MAX);
  fprintf(stderr, "checked payload overflow returned %d\n", (int)result);
  return 1;
#else
  const int32_t inputs[] = {42, -7, 0, INT32_MIN};
  const int32_t expected[] = {1, 10, 1, 10};
  for (size_t index = 0; index < sizeof inputs / sizeof inputs[0]; ++index) {
    int32_t actual = (adamas_union_variant)(inputs[index]);
    if (actual != expected[index]) {
      fprintf(stderr, "input %d: expected %d, got %d\n",
              (int)inputs[index], (int)expected[index], (int)actual);
      return 1;
    }
  }
  return 0;
#endif
}
