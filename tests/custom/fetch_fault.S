# Instruction access faults: fetch outside RAM (M-mode), and a U-mode fetch
# from a PMP region without X. M-mode may fetch from it (no lock bit).
#include "riscv_test.h"
#include "test_macros.h"
#include "trap_util.h"
RVTEST_RV32M
RVTEST_CODE_BEGIN
  INSTALL_HANDLER

  li TESTNUM, 2                      # jump just past the end of the 128 KiB RAM
  la s7, 1f
  li t0, 0x20000
  jr t0
1:CHECK_NTRAPS(1)
  CHECK_TRAP(0, CAUSE_FETCH_ACCESS, 0x20000)
  la t0, trap_log; lw t1, 8(t0); li t2, 0x20000; bne t1, t2, fail   # mepc = target

  li TESTNUM, 3                      # PMP: code executable for U, nox_page RW only
  la t0, nox_page; srli t0, t0, 2; csrw pmpaddr0, t0                 # TOR [0, nox_page) RWX
  la t0, nox_page; srli t0, t0, 2; ori t0, t0, 0x1FF; csrw pmpaddr1, t0   # NAPOT 4 KiB
  li t0, (PMP_TOR|PMP_R|PMP_W|PMP_X) | ((PMP_NAPOT|PMP_R|PMP_W) << 8)
  csrw pmpcfg0, t0
  la s5, 2f
  la s7, 9f                          # resume point after the fetch fault (still U)
  GOTO_U(ucode, 0)
ucode:
  la t0, nox_page
  jalr ra, 0(t0)                     # U-mode fetch without X -> access fault
9:ecall                              # back to M at 2f
2:CHECK_NTRAPS(3)
  la t0, nox_page; la t2, trap_log
  lw t1, 16(t2); li t3, CAUSE_FETCH_ACCESS; bne t1, t3, fail
  lw t1, 20(t2); bne t1, t0, fail    # mtval = faulting fetch address
  CHECK_TRAP_PRIV(1, 0)              # taken from U
  CHECK_TRAP(2, CAUSE_USER_ECALL, 0)

  li TESTNUM, 4                      # M-mode may execute from nox_page
  la t0, nox_page
  jalr ra, 0(t0)
  CHECK_NTRAPS(3)

  RESTORE_ENV_HANDLER
  TEST_PASSFAIL
  TEST_HANDLER_CODE
RVTEST_CODE_END
  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  TRAP_LOG_DATA
  .align 12
nox_page:
  ret
  .align 12
RVTEST_DATA_END
