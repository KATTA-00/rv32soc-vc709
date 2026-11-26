#include "lib.h"

void *memset(void *d, int c, size_t n) {
    unsigned char *p = d;
    while (n--) *p++ = (unsigned char)c;
    return d;
}

void *memcpy(void *d, const void *s, size_t n) {
    unsigned char *p = d;
    const unsigned char *q = s;
    while (n--) *p++ = *q++;
    return d;
}

size_t strlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

int strcmp(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return (unsigned char)*a - (unsigned char)*b;
}

int atoi(const char *s) {
    int neg = 0, v = 0;
    if (*s == '-') { neg = 1; s++; }
    while (*s >= '0' && *s <= '9') v = v * 10 + (*s++ - '0');
    return neg ? -v : v;
}

struct out { char *buf; size_t size, len; };

static void emit(struct out *o, char c) {
    if (o->len + 1 < o->size) o->buf[o->len] = c;
    o->len++;
}

static void emit_field(struct out *o, const char *s, size_t n, int width, int left, char pad) {
    int fill = width > (int)n ? width - (int)n : 0;
    if (!left) while (fill-- > 0) emit(o, pad);
    while (n--) emit(o, *s++);
    if (left) while (fill-- > 0) emit(o, ' ');
}

int vformat(char *buf, size_t size, const char *fmt, va_list ap) {
    struct out o = { buf, size, 0 };
    char tmp[12];
    for (; *fmt; fmt++) {
        if (*fmt != '%') { emit(&o, *fmt); continue; }
        fmt++;
        int left = 0, width = 0;
        char pad = ' ';
        if (*fmt == '-') { left = 1; fmt++; }
        if (*fmt == '0') { pad = '0'; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
        switch (*fmt) {
        case 'd': case 'u': case 'x': {
            uint32_t v = va_arg(ap, uint32_t);
            int neg = (*fmt == 'd') && (int32_t)v < 0;
            uint32_t base = (*fmt == 'x') ? 16 : 10;
            if (neg) v = -v;
            int i = sizeof tmp;
            do { tmp[--i] = "0123456789abcdef"[v % base]; v /= base; } while (v);
            if (neg) {
                if (pad == '0') { emit(&o, '-'); width--; }   /* -0042 */
                else tmp[--i] = '-';
            }
            emit_field(&o, tmp + i, sizeof tmp - i, width, left, pad);
            break;
        }
        case 'c': { char c = (char)va_arg(ap, int); emit_field(&o, &c, 1, width, left, ' '); break; }
        case 's': { const char *s = va_arg(ap, const char *); if (!s) s = "(null)";
                    emit_field(&o, s, strlen(s), width, left, ' '); break; }
        case '%': emit(&o, '%'); break;
        case '\0': fmt--; break;
        default: emit(&o, '%'); emit(&o, *fmt); break;
        }
    }
    if (size) buf[o.len < size ? o.len : size - 1] = '\0';
    return (int)o.len;
}
