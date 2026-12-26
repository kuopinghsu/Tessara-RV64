# The part of a boot ROM: registers have no defined value after reset, so clear them all, then start Zephyr
    .globl _start
_start:
    li   t0, 0x6000
    csrs mstatus, t0
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\r, zero
    .endr
    csrw fcsr, zero
    csrc mstatus, t0
    .irp r, 1,2,3,4,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li   x\r, 0
    .endr
    li   t0, 0x80000000
    jr   t0
