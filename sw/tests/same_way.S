# Lines that share one way of the D-cache: they lie in the same set, a multiple of 1 MiB apart (4 ways), 4 MiB (8 ways) or 16 MiB (16 ways), so their
# lowest tag bits are equal and each of them throws out the one before.  With fast memory, four or more stores to such lines once waited for ever: every line
# was replaced before its store had been written.  The other distances are smaller: there a line leaves because its set is full.
# So there are 9 and 16 lines for a cache with 8 ways, 17 and 32 for one with 16.  STEP, N: only this distance and number of lines.
    .section .text.init, "ax"
    .globl _start
#ifndef STEP
#define STEP 0
#endif
#ifndef N
#define N 0
#endif
#ifndef KINDS
#define KINDS 15
#endif
_start:
    li    s0, 0x80100000
    la    s1, steps
next_step:
    ld    s2, 0(s1)                 # distance of the lines, 0: end
    beqz  s2, pass
    ld    s7, 8(s1)                 # largest number of lines
    la    s6, counts
next_n:
    lbu   s3, 0(s6)                 # number of lines
    beqz  s3, n_done
    bltu  s7, s3, n_done
    li    s4, 4                     # rounds: from the second on the lines are dirty
round:
    slli  s5, s4, 32
    add   s5, s5, s2
    add   s5, s5, s3                # another value for every line, round and distance

#if KINDS & 1
    mv    t0, s0                    # stores alone
    mv    t1, s3
1:  add   t2, s5, t1
    sd    t2, 0(t0)
    add   t0, t0, s2
    addi  t1, t1, -1
    bnez  t1, 1b
    fence
    jal   check
#endif
#if KINDS & 2
    addi  s5, s5, 0x100             # two stores to every line, 16 and more bytes apart, in two passes
    li    t3, 0
2:  mv    t0, s0
    mv    t1, s3
1:  add   t2, s5, t1
    add   t4, t0, t3
    sd    t2, 0(t4)
    add   t0, t0, s2
    addi  t1, t1, -1
    bnez  t1, 1b
    addi  t3, t3, 40
    li    t4, 80
    bne   t3, t4, 2b
    jal   check                     # no fence: the loads look into the store buffer
    fence
    jal   check
#endif
#if KINDS & 4
    addi  s5, s5, 0x100             # a store to a line and a load from the next one
    mv    t0, s0
    mv    t1, s3
1:  add   t2, s5, t1
    sd    t2, 0(t0)
    add   t0, t0, s2
    ld    t4, 0(t0)
    addi  t1, t1, -1
    bnez  t1, 1b
    fence
    jal   check
#endif
#if KINDS & 8
    addi  s5, s5, 0x100             # atomic operations between stores
    mv    t0, s0
    mv    t1, s3
1:  add   t2, s5, t1
    amoswap.d x0, t2, (t0)
    add   t4, t0, s2
    sd    x0, 24(t4)
    add   t0, t0, s2
    addi  t1, t1, -1
    bnez  t1, 1b
    fence
    jal   check
#endif
    addi  s4, s4, -1
    bnez  s4, round
    addi  s6, s6, 1
    j     next_n
n_done:
    addi  s1, s1, 16
    j     next_step

check:                              # independent loads from all lines, the values collected without a branch
    mv    t0, s0
    mv    t1, s3
    li    t5, 0
1:  ld    t2, 0(t0)
    add   t4, s5, t1
    xor   t2, t2, t4
    or    t5, t5, t2
    add   t0, t0, s2
    addi  t1, t1, -1
    bnez  t1, 1b
    bnez  t5, fail
    ret

pass:
    li    t3, 1
    j     end
fail:
    li    t3, 3
end:
    la    t0, tohost
    sd    t3, 0(t0)
1:  j     1b
    .align 3
steps:                              # distance, largest number of lines
#if STEP
    .dword STEP, 255
#else
    .dword 0x1000, 32, 0x10000, 32, 0x100000, 8, 0x200000, 8, 0x400000, 8, 0x1000000, 8
#endif
    .dword 0
counts:
#if N
    .byte N
#else
    .byte 2, 3, 4, 5, 6, 7, 8, 9, 16, 17, 32
#endif
    .byte 0
    .section .tohost, "aw", @progbits
    .align 6
    .globl tohost
tohost: .dword 0
    .align 6
    .globl fromhost
fromhost: .dword 0
