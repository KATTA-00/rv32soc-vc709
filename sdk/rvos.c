/* rvOS runtime for uploaded programs: system calls, the newlib glue
 * (_write, _read, _sbrk, ...), and the C entry that builds argc/argv. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/times.h>
#include <time.h>
#include "rvos.h"
#include "sys.h"                    /* syscall numbers, shared with the kernel (sw/sys.h) */

static inline int32_t sc(uint32_t n, uint32_t a, uint32_t b, uint32_t c) {
    register uint32_t a0 __asm__("a0") = a;
    register uint32_t a1 __asm__("a1") = b;
    register uint32_t a2 __asm__("a2") = c;
    register uint32_t a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return (int32_t)a0;
}

/* ------------------------------------------------------------ rvOS API */
int      rvos_getc(void)            { return sc(SYS_GETC, 0, 0, 0); }
void     rvos_sleep_ms(uint32_t ms) { sc(SYS_SLEEP, (ms + 9) / 10, 0, 0); }
uint32_t rvos_uptime_ms(void)       { return (uint32_t)sc(SYS_UPTIME, 0, 0, 0) * 10u; }
int      rvos_getpid(void)          { return sc(SYS_GETPID, 0, 0, 0); }
void     rvos_yield(void)           { sc(SYS_YIELD, 0, 0, 0); }
int      rvos_wait(int pid)         { return sc(SYS_WAIT, (uint32_t)pid, 0, 0); }
void     rvos_ps(void)              { sc(SYS_PS, 0, 0, 0); }
int rvos_spawn(const char *name, const char *arg, int background) {
    return sc(SYS_SPAWN, (uint32_t)name, (uint32_t)arg, (uint32_t)background);
}

#define READ_CSR64(lo, hi) ({                                              \
    uint32_t h1, l, h2;                                                    \
    do {                                                                   \
        __asm__ volatile("csrr %0, " #hi : "=r"(h1));                      \
        __asm__ volatile("csrr %0, " #lo : "=r"(l));                       \
        __asm__ volatile("csrr %0, " #hi : "=r"(h2));                      \
    } while (h1 != h2);                                                    \
    ((uint64_t)h1 << 32) | l; })
uint64_t rvos_cycles(void)  { return READ_CSR64(cycle, cycleh); }
uint64_t rvos_instret(void) { return READ_CSR64(instret, instreth); }
uint64_t rvos_time_us(void) { return READ_CSR64(time, timeh) / (RVOS_CLOCK_HZ / 1000000u); }

static void write_all(const char *p, size_t n) { sc(SYS_WRITE, (uint32_t)p, n, 0); }

/* ---------------------------------------------------------- newlib glue */
int _write(int fd, const void *buf, size_t len) {
    if (fd != 1 && fd != 2) { errno = EBADF; return -1; }
    const char *p = buf;
    for (size_t left = len; left; ) {
        size_t n = left > 4096 ? 4096 : left;       /* kernel limit per call */
        if (sc(SYS_WRITE, (uint32_t)p, n, 0) < 0) { errno = EFAULT; return -1; }
        p += n;
        left -= n;
    }
    return (int)len;
}

/* stdin: a line at a time, echoed, with backspace, like a terminal in
 * canonical mode. Enter (CR or LF, CR LF counts once) ends a line; Ctrl-D at
 * the start of a line is end-of-file. */
static char line[256];
static size_t line_len, line_pos;
static int last_cr;

int _read(int fd, void *buf, size_t len) {
    if (fd != 0) { errno = EBADF; return -1; }
    if (line_pos == line_len) {
        line_len = line_pos = 0;
        for (;;) {
            int c = rvos_getc();
            if (c == '\n' && last_cr) { last_cr = 0; continue; }
            last_cr = (c == '\r');
            if (c == '\r' || c == '\n') { write_all("\n", 1); line[line_len++] = '\n'; break; }
            if (c == 4) { if (line_len == 0) return 0; continue; }
            if (c == 8 || c == 127) {
                if (line_len) { line_len--; write_all("\b \b", 3); }
                continue;
            }
            if (c >= 32 && c < 127 && line_len < sizeof line - 1) {
                char ch = (char)c;
                line[line_len++] = ch;
                write_all(&ch, 1);
            }
        }
    }
    size_t n = line_len - line_pos;
    if (n > len) n = len;
    memcpy(buf, line + line_pos, n);
    line_pos += n;
    return (int)n;
}

extern char end[];                                  /* app.ld: first byte after .data */
void *_sbrk(ptrdiff_t incr) {
    static char *brk = end;
    char *sp;
    __asm__ volatile("mv %0, sp" : "=r"(sp));
    if (brk + incr > sp - 2048) { errno = ENOMEM; return (void *)-1; }   /* keep clear of the stack */
    char *old = brk;
    brk += incr;
    return old;
}

void _exit(int code) {
    sc(SYS_EXIT, (uint32_t)code, 0, 0);
    for (;;) {}
}

int _close(int fd)                    { (void)fd; errno = EBADF; return -1; }
int _open(const char *p, int f, ...)  { (void)p; (void)f; errno = ENOSYS; return -1; }
int _fstat(int fd, struct stat *st)   { (void)fd; memset(st, 0, sizeof *st); st->st_mode = S_IFCHR; return 0; }
int _isatty(int fd)                   { return fd >= 0 && fd <= 2; }
int _lseek(int fd, int off, int w)    { (void)fd; (void)off; (void)w; errno = ESPIPE; return -1; }
int _kill(int pid, int sig)           { (void)pid; (void)sig; errno = EINVAL; return -1; }
int _getpid(void)                     { return rvos_getpid(); }
int _link(const char *a, const char *b) { (void)a; (void)b; errno = ENOSYS; return -1; }
int _unlink(const char *p)            { (void)p; errno = ENOSYS; return -1; }

int _gettimeofday(struct timeval *tv, void *tz) {   /* time since boot: there is no RTC */
    (void)tz;
    uint64_t us = rvos_time_us();
    tv->tv_sec = (time_t)(us / 1000000u);
    tv->tv_usec = (suseconds_t)(us % 1000000u);
    return 0;
}

clock_t _times(struct tms *t) {                    /* clock(): CPU time ~ time since boot */
    clock_t c = (clock_t)(rvos_time_us() * CLOCKS_PER_SEC / 1000000u);
    if (t) { t->tms_utime = c; t->tms_stime = 0; t->tms_cutime = 0; t->tms_cstime = 0; }
    return c;
}

/* ------------------------------------------------------------ C entry */
extern int main(int argc, char **argv);
extern void __libc_init_array(void);

void __rvos_main(const char *name, const char *args) {
    static char argbuf[64];
    static char *argv[16];
    int argc = 0;
    argv[argc++] = (char *)name;
    if (args) {
        strncpy(argbuf, args, sizeof argbuf - 1);
        for (char *s = argbuf; *s && argc < 15; ) {
            while (*s == ' ') *s++ = '\0';
            if (!*s) break;
            argv[argc++] = s;
            while (*s && *s != ' ') s++;
        }
    }
    argv[argc] = 0;
    setvbuf(stdout, NULL, _IONBF, 0);              /* output appears at once, even before a crash */
    setvbuf(stderr, NULL, _IONBF, 0);
    __libc_init_array();
    exit(main(argc, argv));
}
