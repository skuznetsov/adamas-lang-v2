#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>
int main(void)
{
    alarm(10);
    int p[2];
    if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) || write(p[1], "x", 1) != 1) return 1;
    int32_t slot = p[0];
    struct flow_result out = {0};
    int status = flow(&slot, 0, &out);
    if (status != FLOW_DEADLOCK || slot != -1 || out.value != 0 || out.cleanup != 0) return 2;
    errno = 0;
    if (fcntl(p[0], F_GETFD) != -1 || errno != EBADF) return 3;
    if (close(p[1])) return 4;
    return 0;
}
