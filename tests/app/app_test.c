/* Freestanding test program for the rvOS loader (tests/check_loader.sh).
 * Built with clang/lld against sdk/app.ld + sdk/crt0.S; no C library. */
#include <stdint.h>
#include "sys.h"

static inline int32_t sc(uint32_t n, uint32_t a, uint32_t b, uint32_t c) {
    register uint32_t a0 __asm__("a0") = a;
    register uint32_t a1 __asm__("a1") = b;
    register uint32_t a2 __asm__("a2") = c;
    register uint32_t a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return (int32_t)a0;
}

static unsigned len(const char *s) { unsigned n = 0; while (s[n]) n++; return n; }
static void put(const char *s) { sc(SYS_WRITE, (uint32_t)s, len(s), 0); }
static void putn(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = (char)('0' + v % 10); v /= 10; } while (v);
    put(p);
}
static int eq(const char *a, const char *b) { while (*a && *a == *b) { a++; b++; } return *a == *b; }

static int counter = 5;          /* .data: must read 5 on every run (crt0 restores it) */
static char scratch[256];        /* .bss: must read 0 on every run (crt0 clears it) */

void __rvos_main(const char *name, const char *args) {
    put("app: name="); put(name);
    put(" args="); put(args ? args : "(none)");
    put(" data="); putn((uint32_t)counter);
    put(" bss="); putn((uint8_t)scratch[0]);
    put("\n");
    counter++;
    scratch[0] = 'x';
    if (args && eq(args, "store-kernel")) *(volatile uint32_t *)0x100 = 1;       /* kernel code: never writable */
    if (args && eq(args, "write-mmio"))   *(volatile uint32_t *)0x10000000 = 'X'; /* UART TX */
    if (args && eq(args, "spin"))         for (;;) {}
    sc(SYS_EXIT, (uint32_t)counter, 0, 0);
}
