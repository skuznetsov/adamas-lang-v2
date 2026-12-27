#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

#define CHECK(expression) do { \
    if (!(expression)) { \
        fprintf(stderr, "typed_join:%d: %s\n", __LINE__, #expression); \
        return __LINE__; \
    } \
} while (0)

static int check_value(int mode, int expected)
{
    struct typed_join_result out = {0};
    int status = typed_join(mode, &out);
    if (status != TYPED_JOIN_OK || out.value != expected || out.detail != 0 || out.cleanup != 0) {
        fprintf(stderr, "mode %d: status %d value %d detail %d cleanup %d\n",
                mode, status, out.value, out.detail, out.cleanup);
        return 0;
    }
    return 1;
}

int main(void)
{
    alarm(15);
    CHECK(check_value(0, 42));
    CHECK(check_value(1, -1));
    CHECK(check_value(2, -73));
    CHECK(check_value(3, 84));
    CHECK(check_value(4, -254));
    CHECK(check_value(5, -3840));

    CHECK(check_value(6, 73));
    CHECK(check_value(9, 42));
    CHECK(check_value(13, -146));

    struct typed_join_result out = {0};
    CHECK(typed_join(7, &out) == TYPED_JOIN_CANCELLED && !out.value && out.detail == 1 && !out.cleanup);
    CHECK(typed_join(8, &out) == TYPED_JOIN_OVERFLOW && !out.value && !out.detail && !out.cleanup);
    CHECK(typed_join(12, &out) == TYPED_JOIN_INVALID && !out.value && !out.cleanup);
    for (int mode = 10; mode <= 11; ++mode) {
        CHECK(typed_join(mode, &out) == TYPED_JOIN_INVALID && !out.value && out.detail == 1 && !out.cleanup);
    }
    CHECK(check_value(0, 42));
    return 0;
}
