/* rvOS services for C programs uploaded with rvrun.
 *
 * Standard C works as usual (newlib): printf/scanf (with float), fgets,
 * malloc, string.h, math.h, time(). stdin is the board's console, with echo
 * and backspace line editing; Ctrl-D at the start of a line is end-of-file.
 * Ctrl-C on the console kills the program. There is no file system: fopen()
 * fails.
 *
 * printf/scanf are newlib-nano: no %lld/%llu (print 64-bit values as two
 * halves, or cast to long/double). Float formats (%f %e %g) are linked in
 * automatically when the source uses float/double (rvcc --float forces it).
 *
 * Limits: 64 KiB for code + data + heap + stack together; RV32IM has no
 * floating-point unit, so float/double math is done in software (slow but
 * correct). The core clock is 50 MHz.
 */
#ifndef RVOS_H
#define RVOS_H
#include <stdint.h>

#define RVOS_CLOCK_HZ 50000000u

int      rvos_getc(void);            /* next key from the console: blocks, no echo, no editing */
void     rvos_sleep_ms(uint32_t ms); /* sleep; other tasks run meanwhile (10 ms resolution) */
uint32_t rvos_uptime_ms(void);       /* milliseconds since boot (10 ms resolution) */
uint64_t rvos_time_us(void);         /* microseconds since boot (from mtime, 20 ns resolution) */
uint64_t rvos_cycles(void);          /* core clock cycles since boot */
uint64_t rvos_instret(void);         /* instructions retired since boot */
int      rvos_getpid(void);
void     rvos_yield(void);
/* Run one of rvOS's built-in programs (e.g. "primes", "2000"); background=1
 * returns at once. rvos_wait() returns its exit code. */
int      rvos_spawn(const char *name, const char *arg, int background);
int      rvos_wait(int pid);
void     rvos_ps(void);              /* print the task table */

#endif
