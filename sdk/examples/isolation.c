/* isolation.c: user programs cannot touch the kernel or the hardware.
 *   rvrun sdk/examples/isolation.c            write kernel code -> killed
 *   rvrun sdk/examples/isolation.c leds       write the LED register -> killed
 *   rvrun sdk/examples/isolation.c addr 6000  write any address (hex), e.g. another
 *                                             task's memory (the boot banner shows where) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *what = argc > 1 ? argv[1] : "code";
    volatile unsigned *p = (volatile unsigned *)0x100;               /* kernel code */
    if (!strcmp(what, "leds")) p = (volatile unsigned *)0x10001000;  /* GPIO: the 8 LEDs */
    if (!strcmp(what, "addr") && argc > 2) p = (volatile unsigned *)strtoul(argv[2], 0, 16);
    printf("reading kernel code is allowed: [0x100] = %08x\n", *(volatile unsigned *)0x100);
    printf("now writing to %p (%s)...\n", (void *)p, what);
    *p = 0xDEADBEEF;
    printf("the write went through: %p is this program's own memory\n", (void *)p);
    return 1;
}
