#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

#define CHECK(e) do { if (!(e)) { fprintf(stderr, "pipeline:%d: %s\n", __LINE__, #e); return 1; } } while (0)

int main(void) {
    alarm(10);
    struct pipeline_result out = {0};
    const int capacities[] = {0, 1, 3, 7, 64};
    for (int i = 0; i < 5; ++i) {
        for (int count = 0; count <= 4096; count = 2 * count + 1) {
            CHECK(pipeline(capacities[i], count, &out) == PIPELINE_OK);
            CHECK(out.value == 3 * count && !out.detail && !out.cleanup);
        }
    }
    CHECK(pipeline(-1, 0, &out) == PIPELINE_LIMIT && out.detail == -1);
    CHECK(pipeline(65, 0, &out) == PIPELINE_LIMIT && out.detail == 65);
    CHECK(pipeline(0, 0, NULL) == PIPELINE_INVALID);
    return 0;
}
