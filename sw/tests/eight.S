# The most that can start in one cycle, with 4 issues: four integer instructions, two loads, a store and two of floating point, nine
# (eight with one FP pipe).  Everything waits for one slow division.  The floating-point instructions start from then on, one per
# pipe in each cycle, and the rest becomes ready at once some cycles later, so all ports are busy in the same cycle.  The delay changes from round to round.
# `--stats` counts the cycles by the number of instructions started.
  .option norelax
  .option norvc
  .globl _start
  .text
.macro burst n                      # n: cycles between the division and the rest
  mv    t0, s0
  .rept 3
  div   t0, t0, s1
  .endr
  fmv.d.x f0, t0
  fadd.d f1, f0, f11
  fsub.d f2, f0, f12
  fmadd.d f3, f0, f10, f13
  fadd.d f4, f0, f14
  fmul.d f5, f0, f10
  fsub.d f6, f0, f15
  fadd.d f7, f0, f16
  fmsub.d f8, f0, f10, f17
  .rept \n
  addi  t0, t0, 0                   # one cycle each
  .endr
  ld    a0, 0(t0)
  sd    s4, 8(t0)
  ld    a1, 8(t0)                   # what the store before it writes
  addi  a4, t0, 1
  xori  a5, t0, 2
  addi  a6, t0, 3
  xori  a7, t0, 4
  ld    a2, 16(t0)
  sd    s5, 0(t0)
  ld    a3, 24(t0)
  addi  t3, t0, 5
  xori  t4, t0, 6
  addi  t5, t0, 7
  xori  t6, t0, 8
  .irp r, a0, a1, a2, a3, a4, a5, a6, a7, t3, t4, t5, t6
  add   s4, s4, \r
  .endr
  .irp f, f1, f2, f3, f4, f5, f6, f7, f8
  fmv.x.d t1, \f
  xor   s5, s5, t1
  .endr
  slli  t1, s4, 13
  xor   s4, s4, t1
  srli  t1, s4, 7
  xor   s4, s4, t1
  add   s5, s5, s4
.endm
_start:
  li    t0, 0x2000                  # mstatus.FS: floating point on
  csrs  mstatus, t0
  la    s0, buf
  li    s1, 1
  li    s4, 0x123456789
  li    s5, 0x987654321
  li    s6, 40                      # rounds
  la    t0, num
  .irp f, f10, f11, f12, f13, f14, f15, f16, f17
  fld   \f, 0(t0)
  addi  t0, t0, 8
  .endr
1:
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
  burst \n
  .endr
  andi  t0, s6, 3                   # another line next time
  slli  t0, t0, 6
  la    s0, buf
  add   s0, s0, t0
  addi  s6, s6, -1
  bnez  s6, 1b
  li    gp, 1
  la    t0, tohost
  sd    gp, 0(t0)
2: j    2b

  .data
  .balign 64
buf:
  .dword 0x0123456789abcdef, 0xfedcba9876543210, 3, 4
  .zero 256
num:
  .double 1.5, 2.25, -3.75, 1e10, 0.1, -7.0, 1e-3, 123.456
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .balign 64
  .globl fromhost
fromhost: .dword 0
