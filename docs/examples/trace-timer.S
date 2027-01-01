    .option norvc
    .option norelax
    .section .text.init, "ax"
    .globl _start
_start:
    la      t0, timer_handler
    csrw    mtvec, t0
    li      s0, 0x02004000      # mtimecmp
    li      t0, 0x0200bff8      # mtime
    ld      t1, 0(t0)
    addi    t1, t1, 32
    sd      t1, 0(s0)
    li      t0, 0x80
    csrs    mie, t0
    csrsi   mstatus, 8
    wfi
resumed:
    li      a0, 3              # Report failure unless both CSRs match.
    li      t0, 1
    slli    t0, t0, 63
    ori     t0, t0, 7
    bne     t3, t0, finish
    la      t0, resumed
    bne     t4, t0, finish
    li      a0, 1
finish:
    la      t0, tohost
    sd      a0, 0(t0)
1:  j       1b

    .balign 4
timer_handler:
    csrr    t3, mcause
    csrr    t4, mepc
    li      t5, -1
    sd      t5, 0(s0)          # Deassert the timer interrupt before mret.
2:  csrr    t5, mip
    andi    t5, t5, 0x80
    bnez    t5, 2b
    mret

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost:
    .dword  0
