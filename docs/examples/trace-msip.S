    .option norvc
    .option norelax
    .section .text.init, "ax"
    .globl _start
_start:
    la      t0, machine_handler
    csrw    mtvec, t0
    li      s0, 0x02000000     # CLINT MSIP for hart 0
    li      s1, 0
    csrsi   mie, 8            # Enable machine software interrupts.
    li      t0, 1
    sw      t0, 0(s0)         # Raise MSIP while mstatus.MIE is clear.
    csrsi   mstatus, 8
resumed:
    beqz    s1, resumed
    li      a0, 3
    li      t0, 1
    slli    t0, t0, 63
    ori     t0, t0, 3
    bne     t3, t0, finish
    la      t0, resumed
    bne     t4, t0, finish
    li      a0, 1
finish:
    la      t0, tohost
    sd      a0, 0(t0)
1:  j       1b

    .balign 4
machine_handler:
    csrr    t3, mcause
    csrr    t4, mepc
    sw      zero, 0(s0)       # Clear the CLINT MSIP source.
2:  csrr    t0, mip
    andi    t0, t0, 8
    bnez    t0, 2b
    li      s1, 1
    mret

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost:
    .dword  0
