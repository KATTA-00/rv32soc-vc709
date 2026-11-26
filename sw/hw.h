/* Hardware definitions for the rv32soc platform. */
#ifndef HW_H
#define HW_H
#include <stdint.h>

#define REG32(a) (*(volatile uint32_t *)(a))

/* UART */
#define UART_TX       REG32(0x10000000)
#define UART_RX       REG32(0x10000004)
#define UART_STATUS   REG32(0x10000008)
#define UART_CTRL     REG32(0x1000000C)
#define UART_TX_READY (1u << 0)
#define UART_RX_AVAIL (1u << 1)
#define UART_TX_IDLE  (1u << 3)

/* CLINT */
#define CLINT_MSIP        REG32(0x02000000)
#define CLINT_MTIMECMP_LO REG32(0x02004000)
#define CLINT_MTIMECMP_HI REG32(0x02004004)
#define CLINT_MTIME_LO    REG32(0x0200BFF8)
#define CLINT_MTIME_HI    REG32(0x0200BFFC)

#define GPIO_OUT  REG32(0x10001000)
#define SYSCON    REG32(0x10002000)   /* write: halt simulation with code */

#ifndef CLOCK_HZ
#define CLOCK_HZ 50000000u            /* core clock = mtime rate */
#endif

/* CSR access */
#define csr_read(csr) ({ uint32_t __v; __asm__ volatile("csrr %0, " #csr : "=r"(__v)); __v; })
#define csr_write(csr, val) __asm__ volatile("csrw " #csr ", %0" :: "r"((uint32_t)(val)))
#define csr_set(csr, val)   __asm__ volatile("csrs " #csr ", %0" :: "r"((uint32_t)(val)))
#define csr_clear(csr, val) __asm__ volatile("csrc " #csr ", %0" :: "r"((uint32_t)(val)))

#define MSTATUS_MIE  (1u << 3)
#define MSTATUS_MPIE (1u << 7)
#define MSTATUS_MPP  (3u << 11)
#define MIE_MTIE     (1u << 7)
#define MIE_MEIE     (1u << 11)

/* PMP config byte fields */
#define PMP_R     0x01u
#define PMP_W     0x02u
#define PMP_X     0x04u
#define PMP_TOR   0x08u
#define PMP_NAPOT 0x18u

#endif
