/* hello.c: arguments, standard C library, and rvOS services.
 *   rvrun sdk/examples/hello.c world 42 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "rvos.h"

int main(int argc, char **argv) {
    printf("Hello from a C program on the RISC-V FPGA! (pid %d, up %lu ms)\n",
           rvos_getpid(), (unsigned long)rvos_uptime_ms());
    for (int i = 0; i < argc; i++) printf("  argv[%d] = \"%s\"\n", i, argv[i]);

    char *buf = malloc(64);                       /* heap works too */
    if (!buf) return 1;
    strcpy(buf, "malloc + strcpy");
    printf("  %s ok, %u bytes\n", buf, (unsigned)strlen(buf));
    free(buf);
    return 0;
}
