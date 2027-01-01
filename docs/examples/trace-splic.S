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
    li      t0, 0x200          # Delegate supervisor external interrupts.
    csrw    mideleg, t0
    li      s0, 0x0c000000
    li      s1, 0x0c201004      # Supervisor context claim/complete
    li      s2, 0x10000000     # UART
    li      s3, 0
    li      t0, 1
    sw      t0, 40(s0)         # Priority 1 for UART source 10
    li      t0, 0x0c002080
    li      t1, 1 << 10
    sw      t1, 0(t0)          # Enable source 10 for the supervisor context.
    sw      zero, -4(s1)
    li      t0, 2
    sb      t0, 1(s2)          # Enable the UART transmit-empty interrupt.
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, 0x800
    csrs    mstatus, t0
    la      t0, supervisor
    csrw    mepc, t0
    mret

supervisor:
    li      t0, 0x200
    csrs    sie, t0
    csrsi   sstatus, 2
resumed:
    beqz    s3, resumed
    li      a0, 3
    li      t0, 1
    slli    t0, t0, 63
    ori     t0, t0, 9
    bne     t3, t0, finish
    la      t0, resumed
    bne     t4, t0, finish
    li      t0, 10
    bne     s3, t0, finish
    li      t0, 2
    bne     s4, t0, finish
    li      a0, 1
finish:
    la      t0, tohost
    sd      a0, 0(t0)
1:  j       1b

    .balign 4
supervisor_handler:
    csrr    t3, scause
    csrr    t4, sepc
    lw      s3, 0(s1)          # Claim source ID.
    lbu     s4, 2(s2)          # Read UART IIR and clear transmit-empty.
    fence   iorw, iorw
    sw      s3, 0(s1)          # Complete the claimed source.
    fence   iorw, iorw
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
