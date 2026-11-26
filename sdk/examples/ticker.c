/* ticker.c: runs until stopped. Press Ctrl-C to kill it, or start it with
 * "rvrun --bg sdk/examples/ticker.c" and it ticks while you use the shell. */
#include <stdio.h>
#include "rvos.h"

int main(void) {
    for (unsigned n = 1;; n++) {
        printf("tick %u (pid %d, uptime %lu ms)\n", n, rvos_getpid(), (unsigned long)rvos_uptime_ms());
        rvos_sleep_ms(1000);
    }
}
