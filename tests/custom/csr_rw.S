# Read/write and WARL behaviour of every writable M-mode CSR.
#include "riscv_test.h"
#include "test_macros.h"

#define RW(n, csr, wr, expect) li TESTNUM, n; li t0, wr; csrw csr, t0; csrr t1, csr; li t2, expect; bne t1, t2, fail

RVTEST_RV32M
RVTEST_CODE_BEGIN
  csrr s2, mtvec                 # saved; restored before pass/fail
  csrr s3, pmpcfg0
  csrr s4, pmpaddr0

  RW( 2, mscratch,   0xa5a55a5a, 0xa5a55a5a)
  RW( 3, mepc,       0x12345677, 0x12345674)   # IALIGN=32: low bits read 0
  RW( 4, mcause,     0x8000000b, 0x8000000b)
  RW( 5, mtval,      0xdeadbeef, 0xdeadbeef)
  RW( 6, mie,        0xffffffff, 0x00000888)   # MSIE, MTIE, MEIE only
  RW( 7, mcounteren, 0xffffffff, 0x00000007)   # CY, TM, IR only
  RW( 8, mip,        0xffffffff, 0x00000000)   # all bits read-only, none pending
  RW( 9, mtvec,      0x00001003, 0x00001000)   # direct mode only
  csrw mtvec, s2
  RW(10, misa,       0x00000000, 0x40101100)   # read-only: RV32 I M U
  RW(11, mstatush,   0xffffffff, 0x00000000)
  RW(12, mcountinhibit, 0xffffffff, 0x00000000)
  RW(13, mhpmcounter3,  0xffffffff, 0x00000000)
  RW(14, mhpmevent3,    0xffffffff, 0x00000000)
  RW(15, mstatus,    0x00000800, 0x00000000)   # MPP=01 (S) is not legal -> U
  RW(16, mstatus,    0x00021880, 0x00021880)   # MPRV, MPP=M, MPIE
  RW(17, mstatus,    0xfffdffff, 0x00001888)   # all except MPRV: only MIE/MPIE/MPP stick
  csrw mstatus, zero
  # pmpcfg0 bytes: 02 (W without R -> W cleared), 1f, 8f (L reads 0), 9f
  RW(18, pmpcfg0,    0x9f8f1f02, 0x1f0f1f00)
  RW(19, pmpcfg1,    0xffffffff, 0x00000000)   # entries 4..15 absent
  RW(20, pmpaddr0,   0x89abcdef, 0x89abcdef)
  RW(21, pmpaddr1,   0x01234567, 0x01234567)
  RW(22, pmpaddr2,   0xfedcba98, 0xfedcba98)
  RW(23, pmpaddr3,   0x76543210, 0x76543210)
  RW(24, pmpaddr4,   0xffffffff, 0x00000000)
  RW(25, pmpaddr15,  0xffffffff, 0x00000000)
  csrw pmpcfg0, s3
  csrw pmpaddr0, s4
  RW(26, minstret,   0x00000100, 0x00000100)   # the writing instruction does not count
  RW(27, minstreth,  0x00000005, 0x00000005)
  RW(28, mcycleh,    0x00000007, 0x00000007)

  li TESTNUM, 29                 # mcycle keeps counting after a write
  li t0, 0x100
  csrw mcycle, t0
  csrr t1, mcycle
  bltu t1, t0, fail
  li t2, 0x140
  bgeu t1, t2, fail

  li TESTNUM, 30                 # cycle/instret user aliases track the machine counters
  csrr t0, minstret
  rdinstret t1
  sub t1, t1, t0
  li t2, 1
  bne t1, t2, fail

  csrw mtvec, s2
  TEST_PASSFAIL
RVTEST_CODE_END
  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
