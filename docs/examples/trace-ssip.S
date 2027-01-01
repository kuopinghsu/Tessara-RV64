    .option norvc
    .option norelax
    .section .text.init, "ax"
    .globl _start
_start:
    la      t0, unexpected_trap
    csrw    mtvec, t0
    la      t0, supervisor_handler
    csrw    stvec, t0
    li      t0, -1
    csrw    pmpaddr0, t0
    li      t0, 0x1f
    csrw    pmpcfg0, t0
    csrsi   mideleg, 2         # Delegate supervisor software interrupts.
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, 0x800
    csrs    mstatus, t0
    la      t0, supervisor
    csrw    mepc, t0
    mret

supervisor:
    li      s0, 0
    csrsi   sie, 2             # Enable SSIE.
    csrsi   sip, 2             # Set SSIP while SIE is still clear.
    csrsi   sstatus, 2        # Enable S-mode interrupts.
resumed:
    beqz    s0, resumed
    li      a0, 3
    li      t0, 1
    slli    t0, t0, 63
    ori     t0, t0, 1
    bne     t3, t0, finish
    la      t0, resumed
    bne     t4, t0, finish
    csrr    t0, sip
    andi    t0, t0, 2
    bnez    t0, finish
    li      a0, 1
finish:
    la      t0, tohost
    sd      a0, 0(t0)
1:  j       1b

    .balign 4
supervisor_handler:
    csrr    t3, scause
    csrr    t4, sepc
    csrci   sip, 2             # Clear SSIP before returning.
    li      s0, 1
    sret

    .balign 4
unexpected_trap:
    li      a0, 5
    j       finish

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost:
    .dword  0
