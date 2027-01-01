    .option norvc
    .option norelax
    .section .text.init, "ax"
    .globl _start
_start:
    la      t0, external_handler
    csrw    mtvec, t0
    li      s0, 0x0c000000      # PLIC priority registers
    li      s1, 0x0c200004      # Machine context claim/complete
    li      s2, 0x10000000      # UART base
    li      s3, 0
    li      t0, 1
    sw      t0, 40(s0)          # Source 10 (UART) priority
    li      t0, 0x0c002000
    li      t1, 1 << 10
    sw      t1, 0(t0)           # Enable source 10 for the machine context
    sw      zero, -4(s1)        # Threshold 0
    li      t0, 2
    sb      t0, 1(s2)           # Enable the UART transmit-empty interrupt
    li      t0, 0x800
    csrs    mie, t0
    csrsi   mstatus, 8
resumed:
    beqz    s3, resumed
    li      a0, 3
    li      t0, 1
    slli    t0, t0, 63
    ori     t0, t0, 11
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
external_handler:
    csrr    t3, mcause
    csrr    t4, mepc
    lw      s3, 0(s1)           # Claim and save the PLIC source ID
    lbu     s4, 2(s2)           # Read IIR and clear the UART transmit interrupt
    fence   iorw, iorw
    sw      s3, 0(s1)           # Complete the claimed source
    fence   iorw, iorw
    mret

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost:
    .dword  0
