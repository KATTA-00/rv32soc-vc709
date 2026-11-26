# Target-specific start-up and exit for random tests.
#ifdef RTL
    .section .text.reset, "ax"          # core resets to 0x0
    j _start
#endif
    .section .text.finish, "ax"
    .globl finish
finish:
#ifdef RTL
    li   t0, 1
    la   t1, tohost
    sw   t0, 0(t1)                       # testbench dumps the signature and stops
1:  j    1b
    .section .tohost, "aw"
    .p2align 2
    .globl tohost
tohost: .word 0
#else
    li   a7, 64                          # write(1, sig, 384)
    li   a0, 1
    la   a1, sig
    li   a2, 384
    ecall
    li   a7, 93                          # exit(0)
    li   a0, 0
    ecall
#endif
    .section .sig, "aw"
    .p2align 2
    .globl sig
sig: .zero 128                           # x0..x31; x0 slot stays 0
