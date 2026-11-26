/* Host-side unit test for sw/lib.c: vformat against glibc snprintf, plus the
 * small string helpers. Formats are restricted to what vformat supports. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#define vformat  k_vformat
#define memset   k_memset
#define memcpy   k_memcpy
#define strlen   k_strlen
#define strcmp   k_strcmp
#define atoi     k_atoi
#include "../../sw/lib.c"   /* relative to tests/host */
#undef vformat
#undef memset
#undef memcpy
#undef strlen
#undef strcmp
#undef atoi

static int k_fmt(char *b, size_t n, const char *f, ...) {
    va_list ap; va_start(ap, f); int r = k_vformat(b, n, f, ap); va_end(ap); return r;
}
static int fails = 0, checks = 0;
static void cmp(const char *fmt, const char *got, int gr, const char *exp, int er) {
    checks++;
    if (strcmp(got, exp) || gr != er) {
        if (fails++ < 10) printf("MISMATCH fmt=\"%s\": got \"%s\"(%d) expected \"%s\"(%d)\n", fmt, got, gr, exp, er);
    }
}
int main(void) {
    srand(12345);
    const char *conv = "duxcs%";
    int32_t corners[] = {0, 1, -1, 42, -42, 2147483647, (int32_t)0x80000000, 100000, -99999};
    for (int it = 0; it < 200000; it++) {
        char fmt[32], spec[16]; int n = 0;
        char c = conv[rand() % 6];
        spec[n++] = '%';
        if (c != '%') {
            if (rand() % 3 == 0) spec[n++] = '-';
            if (rand() % 3 == 0 && c != 's' && c != 'c') spec[n++] = '0';
            if (rand() % 2) n += sprintf(spec + n, "%d", rand() % 15);
        }
        spec[n++] = c; spec[n] = 0;
        snprintf(fmt, sizeof fmt, "<%s>", spec);
        size_t size = (rand() % 4 == 0) ? (size_t)(rand() % 12) : 64;   /* exercise truncation */
        char got[64], exp[64];
        memset(got, 'Z', sizeof got); memset(exp, 'Z', sizeof exp);
        int32_t v = (rand() % 2) ? corners[rand() % 9] : (int32_t)((uint32_t)rand() * 2654435761u);
        int gr, er;
        switch (c) {
        case 'd': gr = k_fmt(got, size, fmt, v); er = snprintf(exp, size, fmt, v); break;
        case 'u': case 'x': gr = k_fmt(got, size, fmt, (uint32_t)v); er = snprintf(exp, size, fmt, (unsigned)v); break;
        case 'c': gr = k_fmt(got, size, fmt, 'A' + (v & 15)); er = snprintf(exp, size, fmt, 'A' + (v & 15)); break;
        case 's': { const char *s = (v & 1) ? "hello" : ""; gr = k_fmt(got, size, fmt, s); er = snprintf(exp, size, fmt, s); break; }
        default:  gr = k_fmt(got, size, fmt); er = snprintf(exp, size, fmt); break;
        }
        if (size == 0) { got[0] = exp[0] = 0; }     /* nothing written either way */
        cmp(fmt, got, gr, exp, er);
    }
    /* helpers */
    checks += 6;
    if (k_atoi("123") != 123 || k_atoi("-45") != -45 || k_atoi("7x") != 7) fails++, puts("atoi");
    if (k_strcmp("abc", "abd") >= 0 || k_strcmp("b", "a") <= 0 || k_strcmp("x", "x")) fails++, puts("strcmp");
    if (k_strlen("") || k_strlen("four") != 4) fails++, puts("strlen");
    char buf[8] = "abcdefg"; k_memcpy(buf, "XY", 2); k_memset(buf + 2, '-', 3);
    if (strcmp(buf, "XY---fg")) fails++, puts("memcpy/memset");
    printf("lib host test: %d checks, %d failures -> %s\n", checks, fails, fails ? "FAIL" : "PASS");
    return fails != 0;
}
