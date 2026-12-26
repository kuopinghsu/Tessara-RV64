# Floating-point instructions with an integer result and destination x0: the result must not reach any register.  It once was
# written to the physical register that the next instruction with an integer result got (found by the architecture tests).
  .option norelax
  .globl _start
  .section .text.init, "ax"

# the operation, then GAP instructions without a result, then one whose result must survive
  .macro one op:vararg
  .irp gap, 0, 1, 2, 3, 5
  \op
  .rept \gap
  nop
  .endr
  addi  t1, s2, 1
  xor   t2, t1, s2
  .rept 12
  nop
  .endr
  addi  s1, s1, 1
  addi  t3, s2, 1
  bne   t1, t3, fail
  xor   t3, t3, s2
  bne   t2, t3, fail
  addi  s2, s2, 16
  .endr
  .endm

_start:
  la    t0, fail
  csrw  mtvec, t0
  li    s1, 0                           # number of the check, reported if something is wrong
  li    s2, 0x1230
  li    t0, 0x6000
  csrs  mstatus, t0
  la    a0, data
  fld   fa0, 0(a0)
  fld   fa1, 8(a0)
  flw   fa2, 16(a0)
  flw   fa3, 20(a0)
  li    s3, 3                           # again with warm caches and trained predictors
again:
  one   fmv.x.d   x0, fa0
  one   fmv.x.w   x0, fa2
  one   fclass.d  x0, fa0
  one   fclass.s  x0, fa2
  one   feq.d     x0, fa0, fa1
  one   flt.s     x0, fa2, fa3
  one   fle.d     x0, fa0, fa1
  one   fcvt.w.d  x0, fa0, rtz
  one   fcvt.lu.d x0, fa1, rtz
  one   fcvt.l.s  x0, fa2, rtz
  one   fcvt.wu.s x0, fa3, rtz
  addi  s3, s3, -1
  bnez  s3, again

  csrw  fcsr, x0                        # the flags of such an instruction do count
  la    a0, nan
  fld   fa0, 0(a0)
  flt.d x0, fa0, fa1
  frflags t1
  li    t2, 0x10
  bne   t1, t2, fail
  li    a0, 1
  j     exit
  .p2align 2
fail:
  slli  a0, s1, 1
  ori   a0, a0, 1
  li    t0, 1
  bne   a0, t0, exit
  li    a0, 0xffff                      # never report success from here
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .data
  .p2align 3
data:
  .double 1234.75, 77.5
  .float  -55.25, 99.5
nan:
  .dword  0x7ff0000000000001
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost:
  .dword 0
