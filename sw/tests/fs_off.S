# Floating-point instructions while mstatus.FS is off: illegal instruction, and mtval holds the instruction as it is in
# memory.  A compressed one must not appear in its expanded form (found by Zephyr, which reads mtval to switch the FPU on).
  .option norelax
  .globl _start
  .section .text.init, "ax"
_start:
  la    t0, trap
  csrw  mtvec, t0
  la    a0, data
  la    sp, data
  li    s0, 0                           # exceptions
  li    s1, 0                           # test number, reported if something is wrong
  li    t0, 0x6000
  csrs  mstatus, t0                     # on: all of them work
  li    s2, 0
  jal   ra, body
  li    s1, 100
  bnez  s0, fail
  li    t0, 0x6000
  csrc  mstatus, t0                     # off: every one is refused
  li    s2, 1
  jal   ra, body
  li    s1, 101
  li    t0, 14
  bne   s0, t0, fail
  li    t0, 0x6000
  csrs  mstatus, t0                     # and on again
  li    s0, 0
  li    s2, 0
  jal   ra, body
  li    s1, 102
  bnez  s0, fail
  li    a0, 1
  j     exit
fail:
  slli  a0, s1, 1
  ori   a0, a0, 1
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .p2align 3
body:
  .option push
  .option rvc
  c.fld   fa0, 0(a0)
  c.fld   fs1, 248(a0)
  c.fsd   fa0, 8(a0)
  c.fldsp fa1, 0(sp)
  c.fldsp ft11, 504(sp)
  c.fsdsp fa1, 16(sp)
  c.nop                                 # the next ones start in the middle of a word
  .option norvc
  fld     fa2, 24(a0)
  fsd     fa2, 32(a0)
  flw     fa3, 40(a0)
  .option rvc
  c.fld   fa4, 48(a0)
  .option norvc
  fadd.d  fa5, fa4, fa2
  fmv.x.d t3, fa5
  fmadd.d fa6, fa5, fa4, fa2
  frcsr   t4
  .option pop
  ret

# illegal instruction expected: compare mtval with the bytes at mepc, continue behind them
  .p2align 2
trap:
  addi  s0, s0, 1
  mv    s1, s0
  beqz  s2, fail
  csrr  t0, mcause
  li    t1, 2
  bne   t0, t1, fail
  csrr  t0, mepc
  lhu   t1, 0(t0)
  andi  t2, t1, 3
  addi  t2, t2, -3
  bnez  t2, 1f
  lhu   t2, 2(t0)
  slli  t2, t2, 16
  or    t1, t1, t2
  addi  t0, t0, 2
1:
  addi  t0, t0, 2
  csrw  mepc, t0
  csrr  t2, mtval
  bne   t1, t2, fail
  mret

  .data
  .p2align 6
data:
  .fill 128, 8, 0x3ff0000000000000
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
