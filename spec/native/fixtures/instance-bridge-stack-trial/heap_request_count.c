#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

/* Count only requests made by the generated program. The collector still
   services every request except the explicitly refused one. */
void *GC_malloc(size_t);
int adamas_spec_program(void);

static unsigned requests;
static unsigned fail_at;

void *adamas_spec_counted_allocate(size_t bytes) {
  ++requests;
  if (requests == fail_at) {
    fprintf(stderr, "refusing heap request %u\n", requests);
    return NULL;
  }
  return GC_malloc(bytes);
}

int main(int argc, char **argv) {
  if (argc != 2) {
    fputs("expected a heap request number, or 0 for success\n", stderr);
    return 2;
  }
  /* Preserve the printed prefix when the generated program traps. */
  setvbuf(stdout, NULL, _IONBF, 0);
  fail_at = (unsigned)strtoul(argv[1], NULL, 10);
  int status = adamas_spec_program();
  fprintf(stderr, "heap requests %u\n", requests);
  return status;
}
