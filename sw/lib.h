/* Small freestanding library shared by kernel and user code. Every function
 * here is pure (stack and arguments only), so user tasks may call it without
 * touching kernel memory. */
#ifndef LIB_H
#define LIB_H
#include <stddef.h>
#include <stdint.h>

typedef __builtin_va_list va_list;
#define va_start(ap, last) __builtin_va_start(ap, last)
#define va_arg(ap, type)   __builtin_va_arg(ap, type)
#define va_end(ap)         __builtin_va_end(ap)

void  *memset(void *d, int c, size_t n);
void  *memcpy(void *d, const void *s, size_t n);
size_t strlen(const char *s);
int    strcmp(const char *a, const char *b);
int    atoi(const char *s);
/* printf-style formatting: %d %u %x %c %s %%, width, '0' pad, '-' left-justify */
int    vformat(char *buf, size_t size, const char *fmt, va_list ap);
#endif
