# Svnapot: pages of 64 KiB.  Loads, stores and fetches in all 16 parts of such a page, its replacement by pages of 4 KiB and back, and
# the encodings that are reserved: other sizes, larger pages and pointers with bit 63.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  VA, 0x40000000
  .equ  PA, 0x80400000
  .equ  N,  1 << 63

  .macro smode
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x800
  csrs  mstatus, t0
  la    t0, .Lsmode\@
  csrw  mepc, t0
  mret
.Lsmode\@:
  .endm
  .macro machine
  li    s1, 9
  la    s4, .Lmachine\@
  ecall
.Lmachine\@:
  .endm
  .macro try cause, tval, op:vararg    # in S mode
  li    s1, \cause
  li    s2, \tval
  li    s3, 0
  la    s4, .Ltry\@
  smode
  \op
  j     fail
.Ltry\@:
  beqz  s3, fail
  addi  gp, gp, 2
  .endm
  .macro ptes first, bits, step        # 16 entries from number \first on: a2 is the first page
  slli  t0, a2, 10
  li    t1, \bits
  or    t0, t0, t1
  addi  t1, s8, \first * 8
  li    t2, 16
1:
  sd    t0, 0(t1)
  addi  t0, t0, \step << 10
  addi  t1, t1, 8
  addi  t2, t2, -1
  bnez  t2, 1b
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  # 48 physical pages: each has its number and a function that returns it
  li    t0, PA
  li    t1, 0
1:
  sd    t1, 0(t0)
  slli  t2, t1, 20
  ori   t2, t2, 0x513                  # li a0, number
  sw    t2, 8(t0)
  li    t2, 0x8067                     # ret
  sw    t2, 12(t0)
  li    t2, 4096
  add   t0, t0, t2
  addi  t1, t1, 1
  li    t2, 48
  bne   t1, t2, 1b
  fence.i
  la    s7, root
  la    t0, level1
  la    s8, level0
  srli  t1, t0, 2
  ori   t1, t1, 1
  sd    t1, 8(s7)
  li    t1, (0x80000000 >> 2) | 0xcf
  sd    t1, 16(s7)
  srli  t1, s8, 2
  ori   t1, t1, 1
  sd    t1, 0(t0)
  srli  t0, s7, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma

  li    s6, 3
again:
  # virtual pages 0-15: physical pages 16-31 as one, pages 16-31: 0-15 as one, 32-47: single pages
  li    a2, (PA >> 12) + 16 + 8
  ptes  0, N | 0xcf, 0
  li    a2, (PA >> 12) + 8
  ptes  16, N | 0xcf, 0
  li    a2, (PA >> 12) + 32
  ptes  32, 0xcf, 1
  sfence.vma
  smode
  li    s9, 0
  .macro check                         # page s9 is physical page a3
  li    t0, VA
  slli  t1, s9, 12
  add   s10, t0, t1
  ld    t2, 0(s10)
  bne   t2, a3, fail
  jalr  ra, 8(s10)
  bne   a0, a3, fail
  sd    s10, 24(s10)                   # and seen under its physical address
  li    t0, PA
  slli  t1, a3, 12
  add   t0, t0, t1
  ld    t2, 24(t0)
  bne   t2, s10, fail
  .endm
1:
  li    t0, 32
  mv    a3, s9
  bge   s9, t0, 2f
  xori  a3, s9, 16
2:
  check
  addi  s9, s9, 7                      # all pages, not in their order
  li    t0, 48
  blt   s9, t0, 3f
  addi  s9, s9, -48
3:
  bnez  s9, 1b
  machine
  addi  gp, gp, 2

  # the 64 KiB page becomes 16 single ones, the other way round: 0-15 to 16-31 in reverse order
  li    a2, (PA >> 12) + 31
  ptes  0, 0xcf, -1
  li    t1, VA
  li    t2, 16
  li    t3, 4096
1:
  sfence.vma t1, x0
  add   t1, t1, t3
  addi  t2, t2, -1
  bnez  t2, 1b
  smode
  li    s9, 0
1:
  li    a3, 31
  sub   a3, a3, s9
  check
  addi  s9, s9, 5
  andi  s9, s9, 15
  bnez  s9, 1b
  machine
  addi  gp, gp, 2

  # single pages that lie in memory as the large one would: put together without a fence, both translations are the same
  li    a2, (PA >> 12) + 16
  ptes  0, 0xcf, 1
  sfence.vma
  smode
  li    t0, VA
  ld    t1, 0(t0)
  li    t2, 0x3000
  add   t0, t0, t2
  ld    t1, 0(t0)
  add   t0, t0, t2
  ld    t1, 0(t0)
  jalr  ra, 8(t0)
  machine
  li    a2, (PA >> 12) + 16 + 8
  ptes  0, N | 0xcf, 0
  smode
  li    s9, 0
1:
  addi  a3, s9, 16
  check
  addi  s9, s9, 11
  andi  s9, s9, 15
  bnez  s9, 1b
  machine
  addi  gp, gp, 2

  # rights: read only, D and A clear
  li    a2, (PA >> 12) + 16 + 8
  ptes  0, N | 0xc3, 0
  sfence.vma
  li    a4, VA + 0x9008
  try   15, VA + 0x9008, sd x0, 0(a4)
  try   12, VA + 0x9008, jr a4
  ptes  0, N | 0x47, 0
  sfence.vma
  try   15, VA + 0x9008, sd x0, 0(a4)
  ptes  0, N | 0x87, 0
  sfence.vma
  try   13, VA + 0x9008, ld x5, 0(a4)

  # other sizes: every value of the lowest four bits but 8
  li    s9, 15
1:
  li    t0, 8
  beq   s9, t0, 2f
  li    a2, (PA >> 12) + 16
  add   a2, a2, s9
  slli  t0, a2, 10
  li    t1, N | 0xcf
  or    t0, t0, t1
  sd    t0, 0(s8)
  sfence.vma
  li    a4, VA + 0x10
  try   13, VA + 0x10, ld x5, 0(a4)
  addi  gp, gp, -2
  try   12, VA + 0x10, jr a4
  addi  gp, gp, -2
2:
  addi  s9, s9, -1
  bgez  s9, 1b
  addi  gp, gp, 2
  # a page of 2 MiB with bit 63, a pointer with bit 63
  la    s9, level1
  li    t0, N | (0x80400000 >> 2) | (8 << 10) | 0xcf
  sd    t0, 16(s9)
  srli  t0, s8, 2
  li    t1, N | 1
  or    t0, t0, t1
  sd    t0, 24(s9)
  sfence.vma
  li    a4, VA + 0x400008
  try   13, VA + 0x400008, ld x5, 0(a4)
  li    a4, VA + 0x600008
  try   13, VA + 0x600008, ld x5, 0(a4)
  addi  s6, s6, -1
  bnez  s6, again

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 4
trap:
  csrr  t0, mcause
  li    t1, 9
  bne   t0, s1, fail
  beq   s1, t1, 2f
  csrr  t0, mtval
  bne   t0, s2, fail
  li    s3, 1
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
