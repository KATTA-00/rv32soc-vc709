# U-mode counter access is gated by mcounteren (privileged spec, "Machine
# Counter-Enable Register"). rvOS-style setup: CY, TM, IR enabled; the HPMn
# bits are read-only zero here, so U-mode reads of hpmcounterN[h] must raise
# illegal instruction, as must any M-mode CSR.
#include "riscv_test.h"
#include "test_macros.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN
  li s1, 0                    # traps taken; mtvec_handler increments it
  li t0, 7
  csrw mcounteren, t0
  la t0, 1f
  csrw mepc, t0
  li t0, MSTATUS_MPP
  csrc mstatus, t0            # MPP = U
  mret
1:
  li TESTNUM, 2               # enabled counters: must not trap
  csrr a0, cycle
  csrr a0, time
  csrr a0, instret
  csrr a0, cycleh
  csrr a0, timeh
  csrr a0, instreth
  bnez s1, fail

  li TESTNUM, 3
  csrr a0, hpmcounter3
  li t1, 1
  bne s1, t1, fail
  li TESTNUM, 4
  csrr a0, hpmcounter31
  li t1, 2
  bne s1, t1, fail
  li TESTNUM, 5
  csrr a0, hpmcounter3h
  li t1, 3
  bne s1, t1, fail
  li TESTNUM, 6
  csrr a0, hpmcounter31h
  li t1, 4
  bne s1, t1, fail
  li TESTNUM, 7
  csrr a0, mcycle             # M-mode counter from U-mode
  li t1, 5
  bne s1, t1, fail

  TEST_PASSFAIL

  .align 2
  .global mtvec_handler
mtvec_handler:                # only illegal instruction is expected
  csrr t5, mcause
  li t6, CAUSE_ILLEGAL_INSTRUCTION
  bne t5, t6, fail
  addi s1, s1, 1
  csrr t5, mepc
  addi t5, t5, 4
  csrw mepc, t5
  mret                        # back to U-mode (MPP = U from the trap)

RVTEST_CODE_END
  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
