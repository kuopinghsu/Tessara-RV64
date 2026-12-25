# start-up for bare-metal benchmarks: M mode, no translation, caches on
#include "encoding.h"
    .section ".text.init"
    .globl _start
_start:
    li   t0, MSTATUS_FS
    csrs mstatus, t0
    csrw fcsr, zero
    # registers are uninitialised after reset
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li   x\r, 0
    .endr
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\r, zero
    .endr
    la   t0, trap
    csrw mtvec, t0
    .option push
    .option norelax
    la   gp, __global_pointer$
    .option pop
    la   tp, _end + 63
    and  tp, tp, -64
    li   sp, 0x80400000
    # .bss is zeroed by the program loader
    li   a0, 0
    li   a1, 0
    call main
    call finish
    .p2align 2
trap:
    csrr a0, mcause
    csrr a1, mepc
    csrr a2, mtval
    call bad_trap
