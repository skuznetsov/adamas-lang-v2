/* Reuse the root publication and refusal probe. */
#include "../instance-bridge-live-groups/root_order.c"

void adamas_spec_mark(int32_t delta) {
  fprintf(stderr, "mark %d after request %u\n", delta, requests);
}
