    .option norvc
    .option norelax
    .equ stimecmp, 0x14d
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
    li      t0, 0x20            # Delegate supervisor timer interrupts.
    csrw    mideleg, t0
    li      t0, 2              # Allow S-mode reads of time.
    csrw    mcounteren, t0
    li      t0, 1 << 63        # menvcfg.STCE enables Sstc.
    csrw    menvcfg, t0
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, 0x800          # Set MPP to S-mode.
    csrs    mstatus, t0
    la      t0, supervisor
    csrw    mepc, t0
    mret

supervisor:
    rdtime  t0
    addi    t0, t0, 32
    csrw    stimecmp, t0
    li      t0, 0x20
    csrs    sie, t0
    csrsi   sstatus, 2
    wfi
resumed:
    li      a0, 3
    li      t0, 1
    slli    t0, t0, 63
    ori     t0, t0, 5
    bne     t3, t0, finish
    la      t0, resumed
    bne     t4, t0, finish
    li      a0, 1
finish:
    la      t0, tohost
    sd      a0, 0(t0)
1:  j       1b

    .balign 4
supervisor_handler:
    csrr    t3, scause
    csrr    t4, sepc
    li      t5, -1
    csrw    stimecmp, t5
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
