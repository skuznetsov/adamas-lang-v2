#include "scalar_export.h"
#include <stdio.h>
#include <unistd.h>

static int check(int mode, int status, int value)
{
    struct first_success_result out = {0};
    int actual = first_success(mode, &out);
    if (actual == status && out.value == value && !out.cleanup &&
        (status != FIRST_SUCCESS_OK || !out.detail)) return 0;
    fprintf(stderr, "first_success(%d): status %d value %d detail %d cleanup %d\n",
            mode, actual, out.value, out.detail, out.cleanup);
    return 1;
}

int main(void)
{
    alarm(10);
    return check(0, FIRST_SUCCESS_OK, 31) ||
           check(1, FIRST_SUCCESS_OK, 0) ||
           check(2, FIRST_SUCCESS_OK, -41) ||
           check(3, FIRST_SUCCESS_OK, 42) ||
           check(4, FIRST_SUCCESS_OK, 42) ||
           check(5, FIRST_SUCCESS_CANCELLED, 0) ||
           check(6, FIRST_SUCCESS_INVALID, 0) ||
           check(7, FIRST_SUCCESS_INVALID, 0) ||
           check(8, FIRST_SUCCESS_CANCELLED, 0) ||
           check(9, FIRST_SUCCESS_CANCELLED, 0) ||
           check(10, FIRST_SUCCESS_OVERFLOW, 0) ||
           check(11, FIRST_SUCCESS_DEADLOCK, 0) ||
           check(12, FIRST_SUCCESS_INVALID, 0) ||
           check(13, FIRST_SUCCESS_INVALID, 0) ||
           check(14, FIRST_SUCCESS_OK, -11) ||
           check(15, FIRST_SUCCESS_INVALID, 0) ||
           check(4, FIRST_SUCCESS_OK, 42);
}
