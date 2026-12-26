# FreeRTOS programs on Tessara-RV64: start-up in machine mode, and the assembly parts of tessara_rv64.c
    .section ".text.init", "ax"
    .globl _start
_start:
    csrw mie, zero
    csrw medeleg, zero
    csrw mideleg, zero
    li   t0, 0x2000                 # mstatus.FS: every task inherits it
    csrs mstatus, t0
    csrw fcsr, zero
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li   x\r, 0
    .endr
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\r, zero
    .endr
    .option push
    .option norelax
    la   gp, __global_pointer$
    .option pop
    la   sp, __stack_top
    la   t0, freertos_risc_v_trap_handler
    csrw mtvec, t0
    li   a0, 0                      # .bss is zeroed by the program loader
    li   a1, 0
    call main
    call kv_exit

    .text
# uint64_t fp_hold(uint64_t seed, uint64_t n): fill f0..f31 and fcsr from the seed, compare them n times, return the
# number of differences.  Another task that uses other values may run at any time in between.
    .globl fp_hold
fp_hold:
    addi sp, sp, -96
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11
    fsd  fs\r, 8*\r(sp)
    .endr
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    addi t0, a0, \r
    fmv.d.x f\r, t0
    .endr
    andi a3, a0, 0x7f               # rounding modes 0 to 3, any flags
    fscsr a3
    li   a2, 0
1:
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d t0, f\r
    addi t1, a0, \r
    xor  t0, t0, t1
    snez t0, t0
    add  a2, a2, t0
    .endr
    frcsr t0
    xor  t0, t0, a3
    snez t0, t0
    add  a2, a2, t0
    addi a1, a1, -1
    bnez a1, 1b
    fscsr zero
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11
    fld  fs\r, 8*\r(sp)
    .endr
    addi sp, sp, 96
    mv   a0, a2
    ret

# void user_call(void (*fn)(void *), void *arg, void *sp): run fn in U mode until it executes ecall
    .globl user_call
user_call:
    addi sp, sp, -112
    sd   ra, 0(sp)
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11
    sd   s\r, 8+8*\r(sp)
    .endr
    csrci mstatus, 8                # no interrupt between here and mret
    la   t0, user_ksp
    sd   sp, 0(t0)
    csrw mepc, a0
    li   t0, 0x1800                 # MPP = U, MPIE = 1
    csrc mstatus, t0
    li   t0, 0x80
    csrs mstatus, t0
    mv   a0, a1
    mv   sp, a2
    la   ra, user_exit              # fn may also return
    mret
    .globl user_exit
user_exit:
    ecall
    .globl user_back                # the exception handler lets the task continue here, in M mode, interrupts on
user_back:
    la   t0, user_ksp
    ld   sp, 0(t0)
    ld   ra, 0(sp)
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11
    ld   s\r, 8+8*\r(sp)
    .endr
    addi sp, sp, 112
    ret

# the accesses that PMP has to refuse; four bytes each, because the kernel continues at mepc + 4
    .option push
    .option norvc
    .globl user_ld
user_ld:
    ld   a0, 0(a0)
    ret
    .globl user_sd
user_sd:
    sd   a1, 0(a0)
    ret
    .globl user_jump                # a jump that faults continues at the return address
user_jump:
    jr   a0
    .option pop

    .bss
    .balign 8
user_ksp: .dword 0
