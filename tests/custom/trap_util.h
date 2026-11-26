// Shared trap logging for the directed tests (riscv-tests "p" environment).
//
// INSTALL_HANDLER points mtvec at test_handler. The handler appends
// {mcause, mtval, mepc, previous privilege} to trap_log (s8 = write pointer,
// s1 = number of traps) and then:
//   * ecall from M (env pass/fail)   -> hand over to the env's trap_vector
//   * ecall from U                   -> return to M-mode at address s5
//   * interrupt                      -> silence msip/mtimecmp, return to mepc
//   * other exception                -> resume at s7 if non-zero (then cleared),
//                                       else at mepc+4, in the same mode
// RESTORE_ENV_HANDLER must run before TEST_PASSFAIL.
#define CLINT_MSIP      0x02000000
#define CLINT_MTIMECMP  0x02004000
#define CLINT_MTIME     0x0200BFF8

#define INSTALL_HANDLER   la t0, test_handler; csrw mtvec, t0; la s8, trap_log; li s1, 0; li s7, 0
#define RESTORE_ENV_HANDLER la t0, trap_vector; csrw mtvec, t0

// Enter U-mode at label `target` with mstatus.MPIE = mpie.
#define GOTO_U(target, mpie) \
  la t0, target; csrw mepc, t0; li t0, MSTATUS_MPP; csrc mstatus, t0; \
  li t0, MSTATUS_MPIE; .if mpie; csrs mstatus, t0; .else; csrc mstatus, t0; .endif; mret

// Check trap number idx (0-based) in the log.
#define CHECK_TRAP(idx, cause, tval) \
  la t0, trap_log; lw t1, (idx*16)(t0); li t2, cause; bne t1, t2, fail; \
  lw t1, (idx*16+4)(t0); li t2, tval; bne t1, t2, fail
#define CHECK_TRAP_EPC(idx, label) la t0, trap_log; lw t1, (idx*16+8)(t0); la t2, label; bne t1, t2, fail
#define CHECK_TRAP_PRIV(idx, p)    la t0, trap_log; lw t1, (idx*16+12)(t0); li t2, p; bne t1, t2, fail
#define CHECK_NTRAPS(n)            li t0, n; bne s1, t0, fail

#define TEST_HANDLER_CODE \
  .align 2; \
test_handler: \
  csrr t5, mcause; li t6, CAUSE_MACHINE_ECALL; beq t5, t6, trap_vector; \
  sw t5, 0(s8); csrr t6, mtval; sw t6, 4(s8); csrr t6, mepc; sw t6, 8(s8); \
  csrr t6, mstatus; srli t6, t6, 11; andi t6, t6, 3; sw t6, 12(s8); \
  addi s8, s8, 16; addi s1, s1, 1; \
  bltz t5, 3f; \
  li t6, CAUSE_USER_ECALL; bne t5, t6, 1f; \
  csrw mepc, s5; li t6, MSTATUS_MPP; csrs mstatus, t6; mret; \
1: beqz s7, 2f; csrw mepc, s7; li s7, 0; mret; \
2: csrr t6, mepc; addi t6, t6, 4; csrw mepc, t6; mret; \
3: li t6, CLINT_MSIP; sw zero, 0(t6); li t6, CLINT_MTIMECMP; li t5, -1; sw t5, 4(t6); sw t5, 0(t6); mret

#define TRAP_LOG_DATA  .align 4; trap_log: .zero 512
