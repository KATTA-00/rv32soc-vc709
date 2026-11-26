# PMP permission matrix in U-mode, plus MPRV in M-mode.
#   entry 0  TOR   [0, pageA)            R X   (code; not writable)
#   entry 1  NA4   pageA (one word)      R
#   entry 2  TOR   [pageA, pageA+0x100)  R W   (entry 1 wins for pageA itself)
#   entry 3  NAPOT pageX (4 KiB)         X
# Anything else is unmatched: denied in U-mode, allowed in M-mode.
#include "riscv_test.h"
#include "test_macros.h"
#include "trap_util.h"

#define LOG(i, cause, addrlabel, off, priv) \
  la t0, trap_log; lw t1, (i*16)(t0); li t2, cause; bne t1, t2, fail; \
  lw t1, (i*16+4)(t0); la t2, addrlabel; addi t2, t2, off; bne t1, t2, fail; \
  lw t1, (i*16+12)(t0); li t2, priv; bne t1, t2, fail

RVTEST_RV32M
RVTEST_CODE_BEGIN
  INSTALL_HANDLER
  li TESTNUM, 2
  la t0, pageA;  srli t0, t0, 2; csrw pmpaddr0, t0; csrw pmpaddr1, t0
  la t0, pageA;  addi t0, t0, 0x100; srli t0, t0, 2; csrw pmpaddr2, t0
  la t0, pageX;  srli t0, t0, 2; ori t0, t0, 0x1ff; csrw pmpaddr3, t0
  li t0, (PMP_TOR|PMP_R|PMP_X) | ((PMP_NA4|PMP_R) << 8) | ((PMP_TOR|PMP_R|PMP_W) << 16) | ((PMP_NAPOT|PMP_X) << 24)
  csrw pmpcfg0, t0
  csrr t1, pmpcfg0
  bne t0, t1, fail

  li TESTNUM, 3
  la s5, 2f
  GOTO_U(ucode, 0)
ucode:
  la a1, pageA
  lw t0, 0(a1)            # ok: entry 1 R
  sw t0, 0(a1)            # trap 0: store fault, entry 1 has no W
  lw t0, 4(a1)            # ok: entry 2
  sw t0, 4(a1)            # ok: entry 2
  sw t0, 0x100(a1)        # trap 1: unmatched -> denied for U
  lw t0, 0x100(a1)        # trap 2
  la a2, pageX
  lw t0, 0(a2)            # trap 3: X-only, no R
  jalr ra, 0(a2)          # ok: fetch with X, pageX holds "ret"
  la a3, ucode
  sw t0, 0(a3)            # trap 4: code is R X, not W
  ecall                   # trap 5: back to M
2:CHECK_NTRAPS(6)
  LOG(0, CAUSE_STORE_ACCESS, pageA, 0,     0)
  LOG(1, CAUSE_STORE_ACCESS, pageA, 0x100, 0)
  LOG(2, CAUSE_LOAD_ACCESS,  pageA, 0x100, 0)
  LOG(3, CAUSE_LOAD_ACCESS,  pageX, 0,     0)
  LOG(4, CAUSE_STORE_ACCESS, ucode, 0,     0)

  li TESTNUM, 4           # M-mode ignores PMP (no lock bit)
  la a1, pageA
  sw t0, 0x100(a1)
  sw t0, 0(a1)
  la a2, pageX
  lw t0, 0(a2)
  CHECK_NTRAPS(6)

  li TESTNUM, 5           # MPRV=1, MPP=U: M-mode loads/stores are checked as U
  li t0, MSTATUS_MPP; csrc mstatus, t0
  li t0, MSTATUS_MPRV; csrs mstatus, t0
  lw t0, 0x100(a1)        # trap 6 (taken in M)
  li t0, MSTATUS_MPRV; csrc mstatus, t0
  CHECK_NTRAPS(7)
  LOG(6, CAUSE_LOAD_ACCESS, pageA, 0x100, 3)

  li TESTNUM, 6           # MPRV=1, MPP=M: no restriction
  li t0, MSTATUS_MPP; csrs mstatus, t0
  li t0, MSTATUS_MPRV; csrs mstatus, t0
  lw t0, 0x100(a1)
  li t0, MSTATUS_MPRV; csrc mstatus, t0
  CHECK_NTRAPS(7)

  li t0, -1; csrw pmpaddr0, t0; li t0, PMP_NAPOT|PMP_R|PMP_W|PMP_X; csrw pmpcfg0, t0
  RESTORE_ENV_HANDLER
  TEST_PASSFAIL
  TEST_HANDLER_CODE
RVTEST_CODE_END
  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  TRAP_LOG_DATA
  .align 12
pageA: .zero 0x200
  .align 12
pageX: ret
  .align 12
RVTEST_DATA_END
