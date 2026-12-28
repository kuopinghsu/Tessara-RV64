# The program for the breakpoints and single steps of tb_soc.sv.  The table at the beginning tells the test bench the addresses.
# x8 and x9 belong to the debugger.
    .option norelax
    .section .text.init, "ax"
    .globl _start
_start:
    .option norvc
    j    main
    .option rvc
    .balign 8
    .dword loop, seq, after, trap       # 0x80000008: breakpoints and the handler
    .dword (last - first) / 8           # and the instructions in the order of the steps, with the first one behind them
first:
    .dword s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11, s12, func, f1, s13, trap, t1, t2, t3, s14, s15, after
last:

main:
    la   t0, trap
    csrw mtvec, t0
    li   t0, 0x2008                     # floating point and interrupts on
    csrs mstatus, t0
    csrsi mie, 8                        # software interrupt: pending during some of the steps, it must not be taken there
    la   s2, data
    li   a0, 0
    li   a1, 4
    .option norvc
loop:                                   # breakpoint in a loop
    addi a0, a0, 3
    addi a1, a1, -1
    bnez a1, loop

seq:                                    # from here on in single steps
    li   t0, 7
s1: sd   t0, 0(s2)
s2: ld   t1, 0(s2)
s3: amoadd.d t2, t1, (s2)               # 7, and 14 in the memory
s4: .option rvc
    c.addi t1, 1                        # 8
    .option norvc
s5: beq  t1, t0, fail                   # not taken
s6: bne  t1, t0, s7                     # taken
    j    fail
s7: mul  t3, t1, t0                     # 56
s8: div  t4, t3, t0                     # 8
s9: fcvt.d.l f1, t3
s10: fadd.d f2, f1, f1
s11: fcvt.l.d t5, f2                    # 112
s12: jal  ra, func
s13: ecall                              # the step ends in the handler
s14: fence.i
s15: wfi                                # a step does not wait
    .option rvc
after:                                  # breakpoint at an instruction of 16 bits
    c.addi a2, 1
    c.addi a2, 1
    .option norvc
    li   t0, 0x5555                     # the end: test finisher
    li   t1, 0x00100000
    sw   t0, 0(t1)
1:  j    1b
fail:
    li   t0, 0x3333
    li   t1, 0x00100000
    sw   t0, 0(t1)
1:  j    1b
    .option rvc
func:
    c.addi t5, 1                        # 113
f1: ret

    .p2align 2
    .option norvc
trap:
    csrr t6, mepc
t1: addi t6, t6, 4
t2: csrw mepc, t6
t3: mret

    .bss
    .balign 8
data: .dword 0
