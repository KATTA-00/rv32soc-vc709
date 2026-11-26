/*
 * rvOS: a small preemptive multitasking kernel for the rv32soc core.
 *
 * - Kernel runs in M-mode with interrupts disabled (MIE=0) and is never
 *   re-entered, so it needs no locks: one kernel stack, one trap at a time.
 * - Tasks run in U-mode, each in its own 4 KiB memory region. PMP enforces it:
 *     entry 0 (TOR):   [0, __uro_end)  R+X   shared code and read-only data
 *     entry 1 (NAPOT): the task's 4 KiB region, R+W (not X)
 *   Everything else (kernel data, other tasks, MMIO) faults in U-mode.
 * - Round-robin scheduling, preempted by the CLINT timer at TICK_HZ.
 * - UART receive is interrupt-driven (mip.MEIP); transmit is polled.
 */
#include "hw.h"
#include "sys.h"
#include "lib.h"

#define NTASK    8
#define TASK_MEM 4096
#define ARG_MAX  64
#define PERIOD   (CLOCK_HZ / TICK_HZ)

enum { T_UNUSED, T_READY, T_SLEEP, T_GETC, T_WAIT, T_ZOMBIE };
static const char *const state_name[] = { "unused", "ready", "sleep", "getc", "wait", "zombie" };

struct task {
    uint32_t regs[32];        /* x0..x31; trap.S depends on this layout */
    uint32_t pc;              /* offset 128 */
    int      state;
    int      pid;
    int      parent;
    int      detached;        /* free immediately on exit (nobody will wait) */
    int      wait_pid;
    int      exit_code;
    uint32_t wake;
    uint32_t cpu_ticks;       /* timer ticks spent running */
    char     name[12];
    uint8_t *mem;
};
_Static_assert(__builtin_offsetof(struct task, pc) == 128, "trap.S frame layout");

/* User-side entry points and program table (user.c) */
struct prog { const char *name; int (*main)(const char *arg); const char *help; };
extern const struct prog user_progs[];
extern void u_start(int (*fn)(const char *), const char *arg);
extern int  idle_main(const char *arg);

extern uint8_t __taskmem_start[], __uro_end[];
extern void task_resume(uint32_t *frame) __attribute__((noreturn));

static struct task tasks[NTASK];
static struct task *cur;
static uint32_t ticks;
static uint64_t next_deadline;
static int next_pid;          /* set in kmain: .data is not reloaded on a soft reset */
static int need_resched;
static struct task *woken;     /* task just woken by input: run it next */
static char rxbuf[64];
static uint32_t rx_head, rx_tail;

/* ---------------------------------------------------------------- console */
static void kputc(char c) {
    if (c == '\n') kputc('\r');
    while (!(UART_STATUS & UART_TX_READY)) {}
    UART_TX = (uint8_t)c;
}

static void kputs(const char *s) { while (*s) kputc(*s++); }

static void kprintf(const char *fmt, ...) {
    char buf[128];
    va_list ap;
    va_start(ap, fmt);
    vformat(buf, sizeof buf, fmt, ap);
    va_end(ap);
    kputs(buf);
}

static void __attribute__((noreturn)) halt(uint32_t code) {
    while (!(UART_STATUS & UART_TX_IDLE)) {}   /* drain the UART first */
    SYSCON = code;
    for (;;) {}
}

static void __attribute__((noreturn)) panic(const char *why) {
    kprintf("\n*** KERNEL PANIC: %s mcause=%08x mepc=%08x mtval=%08x\n", why,
            csr_read(mcause), csr_read(mepc), csr_read(mtval));
    halt(0xDEAD);
}

/* ------------------------------------------------------------------ timer */
static uint64_t mtime_now(void) {
    uint32_t hi, lo;
    do { hi = CLINT_MTIME_HI; lo = CLINT_MTIME_LO; } while (hi != CLINT_MTIME_HI);
    return ((uint64_t)hi << 32) | lo;
}

static void timer_set(uint64_t t) {
    /* Order prevents a transient compare match on RV32 (see privileged spec). */
    CLINT_MTIMECMP_HI = 0xFFFFFFFFu;
    CLINT_MTIMECMP_LO = (uint32_t)t;
    CLINT_MTIMECMP_HI = (uint32_t)(t >> 32);
}

static void timer_isr(void) {
    ticks++;
    cur->cpu_ticks++;
    next_deadline += PERIOD;
    uint64_t now = mtime_now();
    if (next_deadline <= now) next_deadline = now + PERIOD;   /* missed ticks: resync */
    timer_set(next_deadline);
    GPIO_OUT = ticks / TICK_HZ;                                  /* LEDs count seconds */
    for (int i = 0; i < NTASK; i++)
        if (tasks[i].state == T_SLEEP && (int32_t)(ticks - tasks[i].wake) >= 0)
            tasks[i].state = T_READY;
    need_resched = 1;
}

/* ------------------------------------------------------------------- uart */
static void uart_isr(void) {
    while (UART_STATUS & UART_RX_AVAIL) {
        char c = (char)(UART_RX & 0xFF);
        struct task *w = 0;
        for (int i = 0; i < NTASK && !w; i++)
            if (tasks[i].state == T_GETC) w = &tasks[i];
        if (w) {                       /* hand the byte straight to a blocked reader */
            w->regs[10] = (uint8_t)c;
            w->state = T_READY;
            woken = w;                 /* run the reader now, not at the next tick */
        } else if (rx_head - rx_tail < sizeof rxbuf) {
            rxbuf[rx_head++ % sizeof rxbuf] = c;
        }                              /* else: buffer full, drop */
    }
}

/* ------------------------------------------------------------------ tasks */
static uint32_t task_pmpaddr(const struct task *t) {
    /* NAPOT encoding of a 4 KiB region: base>>2 with the low (12-3)=9 bits set */
    return ((uint32_t)t->mem >> 2) | ((TASK_MEM >> 3) - 1);
}

static void task_init(struct task *t, const char *name, int (*fn)(const char *), const char *arg) {
    memset(t->regs, 0, sizeof t->regs);
    uint32_t sp = (uint32_t)t->mem + TASK_MEM;
    uint32_t argp = 0;
    if (arg) {                         /* copy the argument string onto the task's stack */
        size_t n = strlen(arg) + 1;
        sp -= n;
        memcpy((void *)sp, arg, n);
        argp = sp;
    }
    t->regs[2]  = sp & ~15u;           /* ABI: 16-byte aligned stack */
    t->regs[10] = (uint32_t)fn;        /* u_start(fn, arg) */
    t->regs[11] = argp;
    t->pc = (uint32_t)u_start;
    size_t i = 0;
    for (; name[i] && i < sizeof t->name - 1; i++) t->name[i] = name[i];
    t->name[i] = '\0';
    t->cpu_ticks = 0;
    t->state = T_READY;
}

static int task_spawn(const struct prog *p, const char *arg, int parent, int detached) {
    for (int i = 1; i < NTASK; i++) {          /* slot 0 is the idle task */
        struct task *t = &tasks[i];
        if (t->state != T_UNUSED) continue;
        t->mem = __taskmem_start + i * TASK_MEM;
        task_init(t, p->name, p->main, arg);
        t->pid = next_pid++;
        t->parent = parent;
        t->detached = detached;
        return t->pid;
    }
    return -2;
}

static struct task *find_pid(int pid) {
    for (int i = 0; i < NTASK; i++)
        if (tasks[i].state != T_UNUSED && tasks[i].pid == pid) return &tasks[i];
    return 0;
}

static void task_exit(struct task *t, int code) {
    t->exit_code = code;
    for (int i = 0; i < NTASK; i++) {          /* orphans are never waited for */
        struct task *c = &tasks[i];
        if (c->state != T_UNUSED && c != t && c->parent == t->pid) {
            c->parent = 0;
            c->detached = 1;
            if (c->state == T_ZOMBIE) c->state = T_UNUSED;
        }
    }
    struct task *p = t->detached ? 0 : find_pid(t->parent);
    if (p && p->state == T_WAIT && p->wait_pid == t->pid) {
        p->regs[10] = (uint32_t)code;          /* parent's wait() returns now */
        p->state = T_READY;
        t->state = T_UNUSED;
    } else if (p) {
        t->state = T_ZOMBIE;                   /* parent will collect it */
    } else {
        t->state = T_UNUSED;
    }
}

static struct task *pick_next(void) {
    int start = cur - tasks;
    for (int i = 1; i <= NTASK; i++) {
        struct task *t = &tasks[(start + i) % NTASK];
        if (t != &tasks[0] && t->state == T_READY) return t;
    }
    return &tasks[0];                          /* idle */
}

/* ----------------------------------------------------- user memory checks */
/* Can task t read [p, p+len)? Mirrors the PMP layout above. */
static int user_readable(const struct task *t, uint32_t p, uint32_t len) {
    if (p + len < p) return 0;
    if (p + len <= (uint32_t)__uro_end) return 1;
    uint32_t b = (uint32_t)t->mem;
    return p >= b && p + len <= b + TASK_MEM;
}

/* Copy a NUL-terminated user string into dst; 0 on success. */
static int copy_user_str(const struct task *t, uint32_t p, char *dst, size_t max) {
    for (size_t i = 0; i < max; i++) {
        if (!user_readable(t, p + i, 1)) return -1;
        dst[i] = *(const char *)(p + i);
        if (dst[i] == '\0') return 0;
    }
    return -1;
}

/* --------------------------------------------------------------- syscalls */
static void sys_ps(void) {
    kprintf("PID  STATE   CPU(ticks)  NAME\n");
    for (int i = 0; i < NTASK; i++) {
        struct task *t = &tasks[i];
        if (t->state == T_UNUSED) continue;
        kprintf("%3d  %-6s  %10u  %s%s\n", t->pid, t == cur ? "run" : state_name[t->state],
                t->cpu_ticks, t->name, t->detached && t->pid > 1 ? " &" : "");
    }
}

static void syscall(struct task *t) {
    uint32_t *r = t->regs;
    uint32_t a0 = r[10], a1 = r[11], a2 = r[12];
    int32_t ret = 0;

    switch (r[17]) {
    case SYS_EXIT:
        task_exit(t, (int32_t)a0);
        return;
    case SYS_WRITE:
        if (a1 > 4096 || !user_readable(t, a0, a1)) { ret = -1; break; }
        for (uint32_t i = 0; i < a1; i++) kputc(((const char *)a0)[i]);
        ret = (int32_t)a1;
        break;
    case SYS_GETC:
        if (rx_head != rx_tail) { ret = (uint8_t)rxbuf[rx_tail++ % sizeof rxbuf]; break; }
        t->state = T_GETC;                     /* uart_isr fills a0 later */
        return;
    case SYS_SLEEP:
        r[10] = 0;
        t->wake = ticks + a0;
        t->state = T_SLEEP;
        return;
    case SYS_YIELD:
        need_resched = 1;
        break;
    case SYS_GETPID:
        ret = t->pid;
        break;
    case SYS_UPTIME:
        ret = (int32_t)ticks;
        break;
    case SYS_SPAWN: {
        char name[16], arg[ARG_MAX];
        if (copy_user_str(t, a0, name, sizeof name)) { ret = -1; break; }
        if (a1 && copy_user_str(t, a1, arg, sizeof arg)) { ret = -1; break; }
        ret = -1;
        for (const struct prog *p = user_progs; p->name; p++)
            if (!strcmp(p->name, name)) { ret = task_spawn(p, a1 ? arg : 0, t->pid, a2 != 0); break; }
        break;
    }
    case SYS_WAIT: {
        struct task *c = find_pid((int32_t)a0);
        if (!c || c->parent != t->pid || c->detached) { ret = -1; break; }
        if (c->state == T_ZOMBIE) { ret = c->exit_code; c->state = T_UNUSED; break; }
        t->wait_pid = c->pid;
        t->state = T_WAIT;                     /* task_exit of the child fills a0 */
        return;
    }
    case SYS_KILL: {
        struct task *v = find_pid((int32_t)a0);
        if (!v || v->pid <= 1 || v->state == T_ZOMBIE) { ret = -1; break; }  /* not idle/shell */
        kprintf("[kernel] killed pid %d (%s)\n", v->pid, v->name);
        task_exit(v, -9);
        if (v == t) return;
        break;
    }
    case SYS_PS:
        sys_ps();
        break;
    case SYS_HALT:
        kprintf("[kernel] halt requested by pid %d, uptime %u ticks\n", t->pid, ticks);
        halt(a0);
    default:
        ret = -1;
    }
    r[10] = (uint32_t)ret;
}

/* ------------------------------------------------------------ trap entry */
static const char *exc_name(uint32_t cause) {
    switch (cause) {
    case 0: return "instruction address misaligned";
    case 1: return "instruction access fault";
    case 2: return "illegal instruction";
    case 3: return "breakpoint";
    case 4: return "load address misaligned";
    case 5: return "load access fault";
    case 6: return "store address misaligned";
    case 7: return "store access fault";
    default: return "exception";
    }
}

uint32_t *trap_handler(uint32_t *frame) {
    struct task *t = cur;
    uint32_t cause = csr_read(mcause);
    if ((csr_read(mstatus) & MSTATUS_MPP) == MSTATUS_MPP || frame != t->regs)
        panic("trap from M-mode");

    if (cause & 0x80000000u) {
        switch (cause & 0x1F) {
        case 7:  timer_isr(); break;
        case 11: uart_isr();  break;
        case 3:  CLINT_MSIP = 0; break;
        default: panic("unexpected interrupt");
        }
    } else if (cause == 8) {                   /* ecall from U-mode */
        t->pc += 4;
        syscall(t);
    } else {                                   /* fault: kill the task, not the system */
        kprintf("\n[kernel] pid %d (%s) killed: %s at pc=%08x, mtval=%08x\n",
                t->pid, t->name, exc_name(cause), t->pc, csr_read(mtval));
        task_exit(t, -1);
    }

    struct task *next = t;
    if (woken && woken->state == T_READY) {
        next = woken;                          /* interactive wake-up beats round-robin */
    } else if (need_resched || t->state != T_READY || t == &tasks[0]) {
        next = pick_next();
    }
    woken = 0;
    need_resched = 0;
    cur = next;
    csr_write(pmpaddr1, task_pmpaddr(next));
    return next->regs;
}

/* ------------------------------------------------------------------- boot */
void kmain(void) {
    next_pid = 1;
    kprintf("\nrvOS booting on rv32soc (5-stage RV32IM)\n");
    kprintf("  misa=%08x  mhartid=%u  tasks=%u x %u B  tick=%u Hz\n",
            csr_read(misa), csr_read(mhartid), NTASK, TASK_MEM, TICK_HZ);
    kprintf("  user rx region [00000000, %08x), task memory at %08x\n",
            (uint32_t)__uro_end, (uint32_t)__taskmem_start);

    /* PMP: entry 0 = shared code/rodata (TOR), entry 1 = current task (NAPOT) */
    csr_write(pmpaddr0, (uint32_t)__uro_end >> 2);
    csr_write(pmpaddr1, 0);
    csr_write(pmpcfg0, (PMP_R | PMP_X | PMP_TOR) | ((PMP_R | PMP_W | PMP_NAPOT) << 8));

    /* Task 0: idle, always runnable, gets the CPU only when nothing else is. */
    tasks[0].mem = __taskmem_start;
    task_init(&tasks[0], "idle", idle_main, 0);
    tasks[0].pid = 0;
    tasks[0].detached = 1;

    int sh = -1;
    for (const struct prog *p = user_progs; p->name; p++)
        if (!strcmp(p->name, "sh")) sh = task_spawn(p, 0, 0, 1);
    if (sh < 0) panic("no shell");

    csr_write(mcounteren, 7);                  /* let U-mode read cycle/time/instret */
    UART_CTRL = 1;                             /* RX interrupt enable */
    next_deadline = mtime_now() + PERIOD;
    timer_set(next_deadline);
    csr_write(mie, MIE_MTIE | MIE_MEIE);

    cur = find_pid(sh);
    csr_write(pmpaddr1, task_pmpaddr(cur));
    kprintf("  starting shell (pid %d)\n\n", sh);
    task_resume(cur->regs);
}
