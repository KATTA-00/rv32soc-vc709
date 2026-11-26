# Entry point of a program uploaded to rvOS. The kernel starts it in U-mode at
# 0x10000 with a0 = program name, a1 = argument string (or 0), a2 = 1 on the
# first run after the upload, sp = top of the program slot.
# First run: save .data (its initial values) to __data_copy. Later runs:
# restore .data from there. Always clear .bss. Then enter C (a0, a1 kept).
    .section .text.start, "ax"
    .globl _start
_start:
    .option push
    .option norelax
    la   gp, __global_pointer$
    .option pop
    la   t0, __data_start
    la   t1, __data_copy
    la   t2, __data_end
    sub  t2, t2, t0                  # size of .data in bytes (multiple of 4)
    mv   t3, t1                      # later runs: source = copy, destination = .data
    mv   t4, t0
    beqz a2, 1f
    mv   t3, t0                      # first run: source = .data, destination = copy
    mv   t4, t1
1:  add  t5, t3, t2                  # end of source
2:  bgeu t3, t5, 3f
    lw   t6, 0(t3)
    sw   t6, 0(t4)
    addi t3, t3, 4
    addi t4, t4, 4
    j    2b
3:  la   t0, __bss_start
    la   t1, __bss_end
4:  bgeu t0, t1, 5f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    4b
5:  call __rvos_main                 # (name, args): never returns
6:  j    6b
