# Trap entry and task resume.
#
# mscratch always holds a pointer to the running task's register frame
# (struct task: x0..x31 at offset 0, pc at offset 128). All traps come from
# U-mode: the kernel runs with MIE=0 and never traps itself unless it has a
# bug, which trap_handler reports as a panic.
    .section .text
    .globl trap_entry
    .p2align 2
trap_entry:
    csrrw sp, mscratch, sp          # sp = frame, mscratch = user sp
    sw   x1, 4(sp)
    sw   x3, 12(sp)
    sw   x4, 16(sp)
    sw   x5, 20(sp)
    sw   x6, 24(sp)
    sw   x7, 28(sp)
    sw   x8, 32(sp)
    sw   x9, 36(sp)
    sw   x10, 40(sp)
    sw   x11, 44(sp)
    sw   x12, 48(sp)
    sw   x13, 52(sp)
    sw   x14, 56(sp)
    sw   x15, 60(sp)
    sw   x16, 64(sp)
    sw   x17, 68(sp)
    sw   x18, 72(sp)
    sw   x19, 76(sp)
    sw   x20, 80(sp)
    sw   x21, 84(sp)
    sw   x22, 88(sp)
    sw   x23, 92(sp)
    sw   x24, 96(sp)
    sw   x25, 100(sp)
    sw   x26, 104(sp)
    sw   x27, 108(sp)
    sw   x28, 112(sp)
    sw   x29, 116(sp)
    sw   x30, 120(sp)
    sw   x31, 124(sp)
    csrr t0, mscratch
    sw   t0, 8(sp)                  # user sp -> frame.x2
    csrr t0, mepc
    sw   t0, 128(sp)                # frame.pc
    mv   a0, sp
    la   sp, __kstack_top
    call trap_handler               # returns the frame to resume in a0
    # fall through

# void task_resume(uint32_t *frame) -- enter user mode on this frame.
    .globl task_resume
task_resume:
    csrw mscratch, a0
    lw   t0, 128(a0)
    csrw mepc, t0
    li   t0, 0x1800
    csrc mstatus, t0                # MPP = U
    li   t0, 0x80
    csrs mstatus, t0                # MPIE = 1: interrupts on in U-mode
    mv   sp, a0
    lw   x1, 4(sp)
    lw   x3, 12(sp)
    lw   x4, 16(sp)
    lw   x5, 20(sp)
    lw   x6, 24(sp)
    lw   x7, 28(sp)
    lw   x8, 32(sp)
    lw   x9, 36(sp)
    lw   x10, 40(sp)
    lw   x11, 44(sp)
    lw   x12, 48(sp)
    lw   x13, 52(sp)
    lw   x14, 56(sp)
    lw   x15, 60(sp)
    lw   x16, 64(sp)
    lw   x17, 68(sp)
    lw   x18, 72(sp)
    lw   x19, 76(sp)
    lw   x20, 80(sp)
    lw   x21, 84(sp)
    lw   x22, 88(sp)
    lw   x23, 92(sp)
    lw   x24, 96(sp)
    lw   x25, 100(sp)
    lw   x26, 104(sp)
    lw   x27, 108(sp)
    lw   x28, 112(sp)
    lw   x29, 116(sp)
    lw   x30, 120(sp)
    lw   x31, 124(sp)
    lw   x2, 8(sp)                  # sp last: it is the frame base
    mret
