/* matmul.c: integer matrix multiply, timed with the cycle and instret counters.
 *   rvrun sdk/examples/matmul.c 40      (up to ~44: three n*n int matrices must fit the heap) */
#include <stdio.h>
#include <stdlib.h>
#include "rvos.h"

int main(int argc, char **argv) {
    int n = argc > 1 ? atoi(argv[1]) : 32;
    if (n < 1 || n > 64) { printf("size must be 1..64\n"); return 2; }
    int *a = malloc(n * n * sizeof *a), *b = malloc(n * n * sizeof *b), *c = malloc(n * n * sizeof *c);
    if (!a || !b || !c) { printf("out of memory\n"); return 1; }
    for (int i = 0; i < n * n; i++) { a[i] = i % 7 - 3; b[i] = i % 5 - 2; }

    uint64_t c0 = rvos_cycles(), i0 = rvos_instret();
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++) {
            int s = 0;
            for (int k = 0; k < n; k++) s += a[i * n + k] * b[k * n + j];
            c[i * n + j] = s;
        }
    uint64_t cyc = rvos_cycles() - c0, ins = rvos_instret() - i0;

    unsigned long sum = 0;                          /* printf here is newlib-nano: no %lld, */
    for (int i = 0; i < n * n; i++) sum = sum * 31 + (unsigned)c[i];   /* so print 32-bit values */
    printf("%dx%d matmul: checksum %08lx, %lu cycles, %lu instructions, CPI %.3f, %.2f ms\n",
           n, n, sum, (unsigned long)cyc, (unsigned long)ins,
           (double)cyc / (double)ins, (double)cyc / (RVOS_CLOCK_HZ / 1000.0));
    return 0;
}
