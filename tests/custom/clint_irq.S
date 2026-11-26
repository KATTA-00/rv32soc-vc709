# CLINT registers and machine interrupts: mtime write/read, mtimecmp
# read-back, msip, timer interrupt, MSI-over-MTI priority, masking by
# mstatus.MIE in M-mode, and U-mode being interruptible regardless of MIE.
#include "riscv_test.h"
#include "test_macros.h"
#include "trap_util.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN
  INSTALL_HANDLER

  li TESTNUM, 2                       # mtime is writable and keeps counting
  li t0, CLINT_MTIME
  li t1, 0x1000
  sw t1, 0(t0)
  sw zero, 4(t0)
  lw t2, 0(t0)
  lw t3, 4(t0)
  bnez t3, fail
  bltu t2, t1, fail
  li t4, 0x1100
  bgeu t2, t4, fail

  li TESTNUM, 3                       # mtimecmp reads back
  li t0, CLINT_MTIMECMP
  li t1, 0x12345678
  sw t1, 0(t0)
  lw t2, 0(t0)
  bne t1, t2, fail
  lw t2, 4(t0)
  li t1, -1
  bne t1, t2, fail                    # high word still at its reset value
  sw t1, 0(t0)

  li TESTNUM, 4                       # MSIP pending but masked by mstatus.MIE=0
  li t0, 8
  csrw mie, t0
  li t0, CLINT_MSIP
  li t1, 1
  sw t1, 0(t0)
  lw t2, 0(t0)
  bne t1, t2, fail
  nop; nop; nop
  csrr t2, mip
  andi t2, t2, 8
  beqz t2, fail
  CHECK_NTRAPS(0)

  li TESTNUM, 5                       # enabling MIE takes it, before the next instruction
  csrsi mstatus, MSTATUS_MIE
1:nop
  CHECK_NTRAPS(1)
  CHECK_TRAP(0, 0x80000003, 0)
  CHECK_TRAP_EPC(0, 1b)
  CHECK_TRAP_PRIV(0, 3)

  li TESTNUM, 6                       # timer interrupt ~200 cycles from now
  li t0, 0x80
  csrw mie, t0
  li t0, CLINT_MTIME
  lw t1, 0(t0)
  lw t3, 4(t0)
  addi t1, t1, 200
  li t2, CLINT_MTIMECMP
  sw t1, 0(t2)
  sw t3, 4(t2)
  li t4, 2000
2:addi t4, t4, -1
  beqz t4, fail
  li t5, 2
  bne s1, t5, 2b
  CHECK_TRAP(1, 0x80000007, 0)

  li TESTNUM, 7                       # MSI and MTI pending together: MSI first
  csrci mstatus, MSTATUS_MIE
  li t0, 0x88
  csrw mie, t0
  li t0, CLINT_MSIP
  li t1, 1
  sw t1, 0(t0)
  li t0, CLINT_MTIMECMP
  sw zero, 0(t0)
  sw zero, 4(t0)                      # mtimecmp = 0: timer pending now
  nop; nop; nop
  csrsi mstatus, MSTATUS_MIE
  nop
  CHECK_NTRAPS(3)                     # handler silenced both sources
  CHECK_TRAP(2, 0x80000003, 0)

  li TESTNUM, 8                       # U-mode takes the interrupt even with MIE=0
  csrci mstatus, MSTATUS_MIE
  li t0, 8
  csrw mie, t0
  li t0, CLINT_MSIP
  li t1, 1
  sw t1, 0(t0)
  la s5, 3f
  GOTO_U(u8, 0)
u8:
  ecall
3:CHECK_NTRAPS(5)
  CHECK_TRAP(3, 0x80000003, 0)
  CHECK_TRAP_EPC(3, u8)
  CHECK_TRAP_PRIV(3, 0)
  CHECK_TRAP(4, CAUSE_USER_ECALL, 0)

  li TESTNUM, 9                       # sub-word msip write, unmapped CLINT offsets
  li t0, CLINT_MSIP
  li t1, 1
  sb t1, 1(t0)                        # byte 1 of msip: bit 0 must not change
  lw t2, 0(t0)
  bnez t2, fail
  li t0, 0x02000008                   # unmapped CLINT offset: writes ignored, reads 0
  li t1, -1
  sw t1, 0(t0)
  lw t2, 0(t0)
  bnez t2, fail
  CHECK_NTRAPS(5)

  csrw mie, zero
  RESTORE_ENV_HANDLER
  TEST_PASSFAIL
  TEST_HANDLER_CODE
RVTEST_CODE_END
  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  TRAP_LOG_DATA
RVTEST_DATA_END
