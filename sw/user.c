/*
 * User-mode programs. These run in U-mode and can touch only their own 4 KiB
 * region (stack) plus shared code/read-only data, so this file must not
 * define writable globals; link.ld fails the build if it does.
 */
#include "sys.h"
#include "lib.h"

/* ------------------------------------------------------------ syscalls */
static inline int32_t syscall3(uint32_t n, uint32_t a, uint32_t b, uint32_t c) {
    register uint32_t a0 __asm__("a0") = a;
    register uint32_t a1 __asm__("a1") = b;
    register uint32_t a2 __asm__("a2") = c;
    register uint32_t a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return (int32_t)a0;
}
#define sys_exit(c)        syscall3(SYS_EXIT, (uint32_t)(c), 0, 0)
#define sys_write(b, n)    syscall3(SYS_WRITE, (uint32_t)(b), (uint32_t)(n), 0)
#define sys_getc()         syscall3(SYS_GETC, 0, 0, 0)
#define sys_sleep(t)       syscall3(SYS_SLEEP, (uint32_t)(t), 0, 0)
#define sys_getpid()       syscall3(SYS_GETPID, 0, 0, 0)
#define sys_uptime()       ((uint32_t)syscall3(SYS_UPTIME, 0, 0, 0))
#define sys_spawn(n, a, b) syscall3(SYS_SPAWN, (uint32_t)(n), (uint32_t)(a), (uint32_t)(b))
#define sys_wait(p)        syscall3(SYS_WAIT, (uint32_t)(p), 0, 0)
#define sys_kill(p)        syscall3(SYS_KILL, (uint32_t)(p), 0, 0)
#define sys_ps()           syscall3(SYS_PS, 0, 0, 0)
#define sys_halt(c)        syscall3(SYS_HALT, (uint32_t)(c), 0, 0)
#define sys_load(n)        syscall3(SYS_LOAD, (uint32_t)(n), 0, 0)

static void puts_(const char *s) { sys_write(s, strlen(s)); }

static void printf(const char *fmt, ...) {
    char buf[128];
    va_list ap;
    va_start(ap, fmt);
    int n = vformat(buf, sizeof buf, fmt, ap);
    va_end(ap);
    sys_write(buf, n < (int)sizeof buf ? n : (int)sizeof buf - 1);
}

/* Every task starts here: the kernel sets a0 = main, a1 = argument. */
void u_start(int (*fn)(const char *), const char *arg) {
    sys_exit(fn(arg));
    for (;;) {}
}

int idle_main(const char *arg) {
    (void)arg;
    for (;;) __asm__ volatile("wfi");
}

/* -------------------------------------------------------------- programs */
static int hello_main(const char *arg) {
    printf("Hello from user mode! I am pid %d%s%s\n", sys_getpid(),
           arg ? ", arg: " : "", arg ? arg : "");
    return 0;
}

static int counter_main(const char *arg) {
    const char *label = arg ? arg : "counter";
    for (int i = 1; i <= 5; i++) {
        printf("[%s/pid %d] %d at tick %u\n", label, sys_getpid(), i, sys_uptime());
        sys_sleep(5);
    }
    return 0;
}

/* CPU-bound work with no syscalls inside the loop: only the timer can take
 * the CPU away, which demonstrates preemption. */
static int spin_main(const char *arg) {
    int rounds = arg ? atoi(arg) : 3;
    uint32_t x = 1;
    for (int r = 1; r <= rounds; r++) {
        uint32_t t0 = sys_uptime();
        for (int i = 0; i < 200000; i++) x = x * 1103515245u + 12345u;
        printf("[spin/pid %d] round %d done, %u ticks, x=%08x\n",
               sys_getpid(), r, sys_uptime() - t0, x);
    }
    return 0;
}

static int primes_main(const char *arg) {
    int n = arg ? atoi(arg) : 1000;
    int count = 0, last = 0;
    uint32_t t0 = sys_uptime();
    for (int k = 2; k <= n; k++) {
        int prime = 1;
        for (int d = 2; d * d <= k; d++)
            if (k % d == 0) { prime = 0; break; }       /* REM: M extension */
        if (prime) { count++; last = k; }
    }
    printf("%d primes <= %d, largest %d (%u ticks)\n", count, n, last, sys_uptime() - t0);
    return 0;
}

/* Memory-heavy: insertion sort of 256 pseudo-random words on the stack, then
 * a check that the result is ordered plus a position-weighted checksum. */
static int sort_main(const char *arg) {
    int rounds = arg ? atoi(arg) : 1;
    uint32_t a[256], seed = 12345;
    for (int r = 1; r <= rounds; r++) {
        for (int i = 0; i < 256; i++) { seed = seed * 1664525u + 1013904223u; a[i] = seed >> 8; }
        for (int i = 1; i < 256; i++) {
            uint32_t v = a[i];
            int j = i - 1;
            while (j >= 0 && a[j] > v) { a[j + 1] = a[j]; j--; }
            a[j + 1] = v;
        }
        uint32_t sum = 0;
        int ok = 1;
        for (int i = 0; i < 256; i++) {
            sum = sum * 31u + a[i];
            if (i && a[i - 1] > a[i]) ok = 0;
        }
        printf("[sort/pid %d] round %d %s checksum=%08x\n", sys_getpid(), r, ok ? "sorted" : "NOT SORTED", sum);
    }
    return 0;
}

/* Measure cycles per instruction of two kernels using the U-mode counters. */
static uint32_t rdcycle(void)   { uint32_t v; __asm__ volatile("rdcycle %0" : "=r"(v)); return v; }
static uint32_t rdinstret(void) { uint32_t v; __asm__ volatile("rdinstret %0" : "=r"(v)); return v; }

static void bench_one(const char *name, int (*fn)(const char *), const char *arg) {
    uint32_t c0 = rdcycle(), i0 = rdinstret();
    fn(arg);
    uint32_t c = rdcycle() - c0, i = rdinstret() - i0;
    printf("  %-7s %9u cycles %9u instrs  CPI %u.%03u\n", name, c, i, c / i, (c % i) * 1000 / i);
}

static int bench_main(const char *arg) {
    (void)arg;
    puts_("bench (includes syscalls and any timer interrupts in the window):\n");
    bench_one("primes", primes_main, "2000");
    bench_one("sort",   sort_main,   "1");
    return 0;
}

/* The remaining programs deliberately break the rules to show isolation. */
static int fault_main(const char *arg) {
    (void)arg;
    puts_("fault: writing the UART register directly from U-mode...\n");
    *(volatile uint32_t *)0x10000000u = 'X';
    puts_("fault: still alive?! (PMP did not stop me)\n");
    return 1;
}

static int peek_main(const char *arg) {
    (void)arg;
    extern char __uro_end[];                    /* kernel data starts here */
    printf("peek: reading kernel memory at %08x...\n", (uint32_t)__uro_end);
    printf("peek: got %08x (PMP did not stop me)\n", *(volatile uint32_t *)__uro_end);
    return 1;
}

static int illegal_main(const char *arg) {
    (void)arg;
    puts_("illegal: reading mstatus (an M-mode CSR) from U-mode...\n");
    uint32_t v;
    __asm__ volatile("csrr %0, mstatus" : "=r"(v));
    printf("illegal: got %08x?!\n", v);
    return 1;
}

static int sh_main(const char *arg);

const struct prog { const char *name; int (*main)(const char *); const char *help; } user_progs[] = {
    { "sh",      sh_main,      0 },
    { "hello",   hello_main,   "print a greeting [arg]" },
    { "counter", counter_main, "count to 5, sleeping between [label]" },
    { "spin",    spin_main,    "CPU-bound loop, shows preemption [rounds]" },
    { "primes",  primes_main,  "count primes with trial division [n]" },
    { "sort",    sort_main,    "insertion-sort 256 words, verify [rounds]" },
    { "bench",   bench_main,   "cycles/instructions/CPI of primes and sort" },
    { "fault",   fault_main,   "store to UART MMIO from U-mode (PMP kills it)" },
    { "peek",    peek_main,    "load kernel data from U-mode (PMP kills it)" },
    { "illegal", illegal_main, "read an M-mode CSR (illegal instruction)" },
    { 0, 0, 0 },
};

/* ---------------------------------------------------------------- shell */
static int readline(char *buf, int max) {
    int n = 0;
    for (;;) {
        char c = (char)sys_getc();
        if (c == '\r' || c == '\n') { puts_("\n"); break; }
        if ((c == 8 || c == 127) && n > 0) { n--; puts_("\b \b"); continue; }
        if (c >= 32 && c < 127 && n < max - 1) { buf[n++] = c; sys_write(&c, 1); }
    }
    buf[n] = '\0';
    return n;
}

/* Split on spaces into at most max tokens; returns the count. */
static int tokenize(char *s, char **tok, int max) {
    int n = 0;
    while (*s && n < max) {
        while (*s == ' ') *s++ = '\0';
        if (!*s) break;
        tok[n++] = s;
        while (*s && *s != ' ') s++;
    }
    return n;
}

static int sh_main(const char *arg) {
    (void)arg;
    char line[64];
    char *tok[12];
    char args[64];
    puts_("rvOS shell. Type 'help'.\n");
    for (;;) {
        puts_("$ ");
        readline(line, sizeof line);
        int n = tokenize(line, tok, 12);
        if (n == 0) continue;
        int bg = (n > 1 && !strcmp(tok[n - 1], "&"));
        if (bg) n--;
        const char *a1 = n > 1 ? tok[1] : 0;

        if (!strcmp(tok[0], "help")) {
            puts_("builtins: help ps kill <pid> uptime sleep <ticks> echo <text> halt\n"
                  "host programs: load <name> (receive one, see rvrun), run [args]; Ctrl-C stops a program\n"
                  "programs (append & to run in background):\n");
            for (const struct prog *p = user_progs; p->name; p++)
                if (p->help) printf("  %-8s %s\n", p->name, p->help);
        } else if (!strcmp(tok[0], "ps")) {
            sys_ps();
        } else if (!strcmp(tok[0], "kill")) {
            if (!a1 || sys_kill(atoi(a1)) < 0) puts_("kill: no such pid (or protected)\n");
        } else if (!strcmp(tok[0], "uptime")) {
            uint32_t t = sys_uptime();
            printf("up %u.%02u s (%u ticks)\n", t / TICK_HZ, t % TICK_HZ, t);
        } else if (!strcmp(tok[0], "sleep")) {
            sys_sleep(a1 ? atoi(a1) : TICK_HZ);
        } else if (!strcmp(tok[0], "echo")) {
            printf("%s\n", a1 ? a1 : "");
        } else if (!strcmp(tok[0], "halt")) {
            sys_halt(0);
        } else if (!strcmp(tok[0], "load")) {
            int r = sys_load(a1 ? a1 : "prog");    /* the kernel reports success or failure */
            if (r == -3) puts_("load: the loaded program is still running; kill it first\n");
        } else {
            if (n > 2) {                           /* programs get all their words: "a b c" */
                size_t k = 0;
                for (int i = 1; i < n; i++) {
                    if (i > 1 && k < sizeof args - 1) args[k++] = ' ';
                    for (const char *s = tok[i]; *s && k < sizeof args - 1; s++) args[k++] = *s;
                }
                args[k] = '\0';
                a1 = args;
            }
            int pid = sys_spawn(tok[0], a1, bg);
            if (pid == -1) printf("%s: unknown command\n", tok[0]);
            else if (pid == -3) puts_("run: the loaded program is already running\n");
            else if (pid == -4) puts_("run: no program loaded (use rvrun on the host)\n");
            else if (pid < 0) puts_("spawn: no free task slots\n");
            else if (bg) printf("[%d] %s started in background\n", pid, tok[0]);
            else {
                int code = sys_wait(pid);
                if (code != 0) printf("[pid %d exited with %d]\n", pid, code);
            }
        }
    }
}
