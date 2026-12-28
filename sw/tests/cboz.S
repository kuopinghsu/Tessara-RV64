# cbo.zero (Zicboz): the line is zero for every later load, and the lines beside it are untouched, whether it was in the cache,
# dirty, in the write buffer or only in the memory; which modes may use it; which addresses fault, with the address in rs1 as xtval.
# A clean behind it brings the zeros to the memory: the DMA device copies them from there.  Page walks go through tables that are
# being cleared.  FENCE.I behind it writes the line back, too.
  .option norelax
  .option norvc
  .option arch, +zicbom, +zicboz
  .globl _start
  .section .text.init, "ax"
  .equ DMA, 0x10001000
  .equ SRC, 0x80200000
  .equ DST, 0x80310000
  .equ VA,  0x40000000

  .macro fill reg, val
  li    t0, \val
  .irp  o, 0, 8, 16, 24, 32, 40, 48, 56
  sd    t0, \o(\reg)
  .endr
  .endm
  .macro same reg, val
  li    t1, \val
  .irp  o, 0, 8, 16, 24, 32, 40, 48, 56
  ld    t0, \o(\reg)
  bne   t0, t1, fail
  .endr
  .endm
  .macro copy from, to                       # one line, behind the cache
  sd    \from, 0(s0)
  sd    \to, 8(s0)
  li    t0, 64
  fence
  sd    t0, 16(s0)
  fence
  .endm
  .macro next
  addi  a0, a0, 256
  addi  a1, a1, 256
  addi  gp, gp, 2
  .endm
  .macro try cause, tval, op:vararg          # \op has to fault
  li    s1, \cause
  li    s2, \tval
  li    s3, 0
  la    s4, .Ltry\@
  \op
  j     fail
.Ltry\@:
  beqz  s3, fail
  addi  gp, gp, 2
  .endm
  .macro user mode, menv, senv
  li    t0, \menv
  csrw  menvcfg, t0
  li    t0, \senv
  csrw  senvcfg, t0
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, \mode << 11
  csrs  mstatus, t0
  la    t0, .Luser\@
  csrw  mepc, t0
  mret
.Luser\@:
  .endm
  .macro machine
  li    s1, 8
  la    s4, .Lmachine\@
  ecall
.Lmachine\@:
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr1, t0
  li    t0, 0x1f << 8
  csrw  pmpcfg0, t0
  li    s0, DMA
  li    a0, SRC
  li    a1, DST
  li    s6, 3
again:
  # 1: a line that is not in the cache; any address in it
  addi  a2, a0, 29
  cbo.zero (a2)
  same  a0, 0
  next
  # 2: dirty, and still in the write buffer, between two others
  addi  a2, a0, 64
  addi  a3, a0, 128
  fill  a0, 0x11
  fill  a2, 0x22
  fill  a3, 0x33
  cbo.zero (a2)
  same  a2, 0
  same  a0, 0x11
  same  a3, 0x33
  # stores behind it
  li    t0, 0x55
  sb    t0, 9(a2)
  ld    t1, 8(a2)
  li    t2, 0x5500
  bne   t1, t2, fail
  ld    t1, 0(a2)
  bnez  t1, fail
  next
  # 3: the zeros reach the memory
  fill  a0, 0x44
  cbo.clean (a0)
  fill  a1, 0x45
  cbo.zero (a0)
  cbo.clean (a0)
  copy  a0, a1
  cbo.inval (a1)
  same  a1, 0
  next
  # ... also with fence.i, as the line of a program would have to
  fill  a0, 0x46
  cbo.flush (a0)
  cbo.zero (a0)
  fence.i
  copy  a0, a1
  cbo.inval (a1)
  same  a1, 0
  next
  # 4: the line was clean, or dirty
  fill  a0, 0x47
  cbo.clean (a0)
  cbo.zero (a0)
  same  a0, 0
  fill  a0, 0x48
  cbo.zero (a0)
  cbo.clean (a0)
  same  a0, 0
  next
  # 5: many lines, more than the cache has: all zero, and nothing else is
  li    t2, 0x80400000
  li    t3, 24 * 1024
  add   t3, t3, t2
  mv    t4, t2
1:
  sd    t4, 0(t4)
  sd    t4, 56(t4)
  addi  t4, t4, 64
  bne   t4, t3, 1b
  mv    t4, t2
1:                                           # every other line
  cbo.zero (t4)
  addi  t4, t4, 128
  bne   t4, t3, 1b
  mv    t4, t2
1:
  ld    t0, 0(t4)
  bnez  t0, fail
  ld    t0, 56(t4)
  bnez  t0, fail
  addi  t4, t4, 64
  ld    t0, 0(t4)
  bne   t0, t4, fail
  ld    t0, 56(t4)
  bne   t0, t4, fail
  addi  t4, t4, 64
  bne   t4, t3, 1b
  addi  gp, gp, 2
  # 6: behind a branch that is predicted wrong it does nothing
  fill  a0, 0xdd
  div   t2, a0, s6
  and   t2, t2, x0
  beqz  t2, 1f
  cbo.zero (a0)
1:
  same  a0, 0xdd
  next
  # 7: atomic operations and a reservation behind it
  fill  a0, 0x70
  cbo.zero (a0)
  li    t0, 7
  amoadd.d t1, t0, (a0)
  bnez  t1, fail
  lr.d  t1, (a0)
  bne   t1, t0, fail
  sc.d  t1, t0, (a0)
  bnez  t1, fail
  next
  addi  s6, s6, -1
  bnez  s6, again

  # 8: devices and addresses without memory
  li    a2, 0x10000007
  try   7, 0x10000007, cbo.zero 0(a2)
  li    a2, 0x123456789abcdef1
  try   7, 0x123456789abcdef1, cbo.zero 0(a2)
  # 9: who may use it
  fill  a0, 0x91
  user  1, 0x00, 0x80

  li    s1, 2
  la    s4, 2f
1:
  cbo.zero (a0)
  j     fail
2:
  user  1, 0x80, 0x00
  cbo.zero (a0)
  same  a0, 0
  machine
  fill  a0, 0x92
  user  0, 0x80, 0x00
  li    s1, 2
  la    s4, 2f
  cbo.zero (a0)
  j     fail
2:
  same  a0, 0x92
  user  0, 0x00, 0x80
  li    s1, 2
  la    s4, 2f
  cbo.zero (a0)
  j     fail
2:
  user  0, 0x80, 0x80
  cbo.zero (a0)
  same  a0, 0
  machine

  addi  gp, gp, 2
  # 10: PMP: read only
  li    t0, 0x80500000 >> 2 | 0x1ff
  csrw  pmpaddr0, t0
  li    t0, 0x99
  csrs  pmpcfg0, t0
  li    a2, 0x80500123
  try   7, 0x80500123, cbo.zero 0(a2)
  li    a2, 0x80500100
  ld    t0, 0(a2)
  # 11: page faults, in S mode with Sv39: read only, D clear, not mapped; the address is the one in rs1
  la    t0, root
  la    t1, level1
  la    t2, level0
  srli  t3, t1, 2
  ori   t3, t3, 1
  sd    t3, 8(t0)
  li    t3, (0x80000000 >> 2) | 0xcf
  sd    t3, 16(t0)
  srli  t3, t2, 2
  ori   t3, t3, 1
  sd    t3, 0(t1)
  li    t3, (0x80600000 >> 2) | 0xc7
  sd    t3, 0(t2)
  li    t3, (0x80601000 >> 2) | 0xc3
  sd    t3, 8(t2)
  li    t3, (0x80602000 >> 2) | 0x47
  sd    t3, 16(t2)
  srli  t0, t0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  user  1, 0x80, 0x00
  li    a2, VA + 0x47
  cbo.zero (a2)
  machine
  .irp  o, 0x1123, 0x2fff, 0x3040
  user  1, 0x80, 0x00
  li    a2, VA + \o
  li    s1, 15
  li    s2, VA + \o
  la    s4, 2f
  li    s3, 0
  cbo.zero (a2)
  j     fail
2:
  beqz  s3, fail
  .endr
  addi  gp, gp, 2
  # 12: clear a page table while loads behind a wrong branch walk through it, then use new entries
  li    s7, 40
  la    s8, level0
  li    s9, (0x80600000 >> 2) | 0xc7
  user  1, 0x80, 0x00
1:
  li    t3, VA
  ld    t0, 0(t3)                            # in the TLB
  sfence.vma
  andi  t2, s7, 1
  div   t1, s7, s6                           # by zero: slow
  beqz  t2, 2f
  ld    t0, 0(t3)
2:
  cbo.zero (s8)
  ld    t0, 0(s8)
  bnez  t0, fail
  ld    t0, 16(s8)
  bnez  t0, fail
  sd    s9, 0(s8)
  sfence.vma
  li    t0, 0x1234
  sd    t0, 0(t3)
  ld    t1, 0(t3)
  bne   t0, t1, fail
  addi  s7, s7, -1
  bnez  s7, 1b
  machine

  li    gp, 1
  j     out
fail:
out:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 4
trap:                                        # s1, s2: cause and address expected, s4: where to go on
  csrr  t0, mcause
  li    t1, 8                                # ecall of U or S
  beq   s1, t1, 1f
  bne   t0, s1, fail
  li    t1, 2
  beq   s1, t1, 2f                           # the instruction in mtval: Spike looks at it
  csrr  t0, mtval
  bne   t0, s2, fail
  li    s3, 1
  j     2f
1:
  andi  t0, t0, ~1
  bne   t0, s1, fail
2:
  li    t0, 0x1800
  csrs  mstatus, t0
  csrw  mepc, s4
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
root:   .fill 512, 8, 0
level1: .fill 512, 8, 0
level0: .fill 512, 8, 0
