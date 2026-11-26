/* guess.c: interactive input with scanf. Type numbers on the console. */
#include <stdio.h>
#include <stdlib.h>
#include "rvos.h"

int main(void) {
    srand((unsigned)rvos_cycles());
    int secret = rand() % 100 + 1, guess = 0, tries = 0;
    printf("I picked a number from 1 to 100. Your guess? ");
    while (scanf("%d", &guess) == 1) {
        tries++;
        if (guess == secret) { printf("Correct in %d tries!\n", tries); return 0; }
        printf("%s. Again? ", guess < secret ? "Higher" : "Lower");
    }
    printf("\nbye\n");
    return 0;
}
