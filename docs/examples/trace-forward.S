    .option norvc
    .option norelax
    .section .text.init, "ax"
    .globl _start
_start:
    la      s0, sample_data
    li      a2, 42
    li      t1, -1
    li      t2, 3
    divu    t3, t1, t2      # Hold retirement while the store and load execute.
sample_store:
    sd      a2, 0(s0)
sample_load:
    ld      a1, 0(s0)
    addi    a0, a1, -41
    la      t0, tohost
    sd      a0, 0(t0)
1:  j       1b

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost:
    .dword  0

    .data
    .balign 64
sample_data:
    .dword  0
