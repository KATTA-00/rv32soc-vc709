# Reserved encodings must raise illegal instruction with mtval = the
# instruction bits and mepc = its address. Also mret from U-mode, an
# unimplemented CSR, and a write to a read-only CSR.
#include "riscv_test.h"
#include "test_macros.h"
#include "trap_util.h"

#define ILL(n, enc) \
  li TESTNUM, n; mv a0, s1; 1: .word enc; addi a0, a0, 1; bne a0, s1, fail; \
  addi t0, s8, -16; lw t1, 0(t0); li t2, CAUSE_ILLEGAL_INSTRUCTION; bne t1, t2, fail; \
  lw t1, 4(t0); li t2, enc; bne t1, t2, fail; lw t1, 8(t0); la t2, 1b; bne t1, t2, fail

RVTEST_RV32M
RVTEST_CODE_BEGIN
  INSTALL_HANDLER
  ILL( 2, 0x40001013)   # slli with funct7=0100000
  ILL( 3, 0x20005013)   # srli/srai with funct7=0010000
  ILL( 4, 0x40001033)   # sll with funct7=0100000
  ILL( 5, 0x40002033)   # slt with funct7=0100000
  ILL( 6, 0x00002067)   # jalr funct3=010
  ILL( 7, 0x00002063)   # branch funct3=010
  ILL( 8, 0x00003063)   # branch funct3=011
  ILL( 9, 0x00003003)   # ld (RV64)
  ILL(10, 0x00006003)   # lwu (RV64)
  ILL(11, 0x00007003)   # load funct3=111
  ILL(12, 0x00003023)   # sd (RV64)
  ILL(13, 0x00004023)   # store funct3=100
  ILL(14, 0x0000200f)   # misc-mem funct3=010
  ILL(15, 0x10200073)   # sret (no S-mode)
  ILL(16, 0x7b200073)   # dret (no debug mode)
  ILL(17, 0x00004073)   # system funct3=100
  ILL(18, 0x0000001b)   # addiw (RV64 OP-IMM-32)
  ILL(19, 0x00000001)   # 16-bit (C extension) encoding
  ILL(20, 0x00000000)
  ILL(21, 0xffffffff)
  ILL(22, 0x180020f3)   # csrr x1, satp (not implemented)
  ILL(23, 0xf1409073)   # csrw mhartid, x1 (read-only)
  ILL(24, 0x7a0020f3)   # csrr x1, tselect (no debug triggers)

  li TESTNUM, 25        # mret in U-mode is illegal
  mv a0, s1
  la s5, 2f
  GOTO_U(umret, 0)
umret:
  mret
  ecall
2:addi a0, a0, 2; bne a0, s1, fail
  addi t0, s8, -32; lw t1, 0(t0); li t2, CAUSE_ILLEGAL_INSTRUCTION; bne t1, t2, fail
  lw t1, 12(t0); bnez t1, fail                       # came from U

  RESTORE_ENV_HANDLER
  TEST_PASSFAIL
  TEST_HANDLER_CODE
RVTEST_CODE_END
  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  TRAP_LOG_DATA
RVTEST_DATA_END
