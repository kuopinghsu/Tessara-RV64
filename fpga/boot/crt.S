# Start of the boot program and of the self test: M mode, all interrupts off
    .section .text.init, "ax"
    .globl _start
_start:
    csrw mie, zero
    la   t0, trap_entry
    csrw mtvec, t0
    li   t0, 3 << 13            # FPU on
    csrs mstatus, t0
    la   sp, _stack
    la   t0, _bss
    la   t1, _end
1:  bgeu t0, t1, 2f
    sd   zero, 0(t0)
    addi t0, t0, 8
    j    1b
2:  call main
3:  wfi
    j    3b

    .p2align 2
trap_entry:
    addi sp, sp, -256
    .irp r, 1,5,6,7,10,11,12,13,14,15,16,17,28,29,30,31
    sd   x\r, \r * 8(sp)
    .endr
    csrr a0, mcause
    csrr a1, mepc
    csrr a2, mtval
    call trap
    .irp r, 1,5,6,7,10,11,12,13,14,15,16,17,28,29,30,31
    ld   x\r, \r * 8(sp)
    .endr
    addi sp, sp, 256
    mret

# start(address, a1): run a loaded program with a0 = hart, a1 = second argument, for example a device tree
    .section .text
    .globl start
start:
    mv   t0, a0
    csrr a0, mhartid
    csrw mtvec, zero
    fence
    fence.i
    jr   t0
