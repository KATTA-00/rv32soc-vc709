/* mathdemo.c: floating point (in software: RV32IM has no FPU) and math.h. */
#include <math.h>
#include <stdio.h>
#include "rvos.h"

int main(void) {
    uint64_t c0 = rvos_cycles();
    double pi = 0;                                  /* Leibniz series */
    for (int k = 0; k < 20000; k++) pi += (k % 2 ? -4.0 : 4.0) / (2 * k + 1);
    printf("pi (20000 terms)  = %.6f  (M_PI = %.6f)\n", pi, M_PI);
    printf("sqrt(2)           = %.9f\n", sqrt(2.0));
    printf("sin(pi/6)         = %.6f\n", sin(M_PI / 6));
    printf("exp(1)            = %.6f\n", exp(1.0));
    printf("float 1/3         = %f\n", 1.0f / 3.0f);
    printf("%.1f Mcycles at 50 MHz\n", (double)(rvos_cycles() - c0) / 1e6);
    return 0;
}
