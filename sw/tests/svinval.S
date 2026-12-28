# Svinval: many pages get new entries, then one sinval.vma for each, and one sfence.inval.ir behind them.  From there on every load
# and every fetch has to use the new ones.  Which modes may use the three instructions, with and without mstatus.TVM.  Zawrs: a wrs
# ends also with a valid reservation and no interrupt, in every mode and with mstatus.TW.  Traps are counted in s8.
  .option norelax
  .option norvc
  .option arch, +svinval, +zawrs
  .globl _start
  .section .text.init, "ax"
  .equ  PAGES, 40                      # more than the first-level TLBs have entries
  .equ  PA,    0x80400000
  .equ  VA,    0x40000000

  .macro mode prv, bits                # go on in this mode, with TVM, TW as in bits
  li    t0, 0x301800
  csrc  mstatus, t0
  li    t0, (\prv << 11) | \bits
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  .endm
  .macro try traps                     # all of them; so many may trap
  li    s8, 0
  la    t1, word
  sfence.w.inval
  sinval.vma x0, x0
  sinval.vma t1, x0
  sinval.vma t1, a1
  sfence.inval.ir
  lr.d  t2, (t1)
  wrs.nto
  lr.d  t2, (t1)
  wrs.sto
  wrs.nto
  addi  gp, gp, 2
  li    t0, \traps
  bne   s8, t0, fail
  ecall                                # back to M mode
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    gp, 1
  li    a1, 5
  # every page holds its number and a function that returns it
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
  li    t2, PAGES
  bne   t1, t2, 1b
  la    s0, root
  la    s1, level1
  la    s2, level0
  li    t0, (0x80000000 >> 2) | 0xcf   # the program, for S mode
  sd    t0, 16(s0)
  srli  t0, s1, 2
  ori   t0, t0, 1
  sd    t0, 8(s0)
  srli  t0, s2, 2
  ori   t0, t0, 1
  sd    t0, 0(s1)
  li    s5, 0                          # virtual page n is physical page (n + s5) % PAGES
  jal   s4, entries
  srli  t0, s0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  fence.i
  mode  1, 0
  li    s3, 12                         # rounds
round:
  jal   s4, check                      # also fills the TLBs with the entries that become old
  addi  s5, s5, 7
  li    t0, PAGES
  blt   s5, t0, 1f
  sub   s5, s5, t0
1:
  jal   s4, entries
  sfence.w.inval
  li    t0, VA
  li    t1, PAGES
  li    t2, 4096
1:
  sinval.vma t0, x0
  add   t0, t0, t2
  addi  t1, t1, -1
  bnez  t1, 1b
  sfence.inval.ir
  addi  s3, s3, -1
  bnez  s3, round
  jal   s4, check
  ecall
  csrw  satp, x0

  .equ  TVM, 1 << 20
  .equ  TW,  1 << 21
  try   0                              # M mode
  mode  3, TVM | TW
  try   0
  mode  1, 0
  try   0
  mode  1, TVM | TW
  try   3                              # sinval.vma only
  mode  0, 0
  try   5
  mode  0, TVM | TW
  try   5
  li    a0, 1
  j     exit

entries:
  li    t1, 0
1:
  add   t0, t1, s5
  li    t2, PAGES
  blt   t0, t2, 2f
  sub   t0, t0, t2
2:
  slli  t0, t0, 10
  li    t2, (PA >> 2) | 0xcf
  add   t0, t0, t2
  slli  t2, t1, 3
  add   t2, t2, s2
  sd    t0, 0(t2)
  addi  t1, t1, 1
  li    t2, PAGES
  bne   t1, t2, 1b
  jr    s4

check:
  li    s6, 0
1:
  slli  s7, s6, 12
  li    t0, VA
  add   s7, s7, t0
  add   a2, s6, s5
  li    t0, PAGES
  blt   a2, t0, 2f
  sub   a2, a2, t0
2:
  addi  gp, gp, 2
  ld    a3, 0(s7)
  bne   a3, a2, fail
  jalr  ra, 8(s7)
  bne   a0, a2, fail
  addi  s6, s6, 1
  li    t0, PAGES
  bne   s6, t0, 1b
  jr    s4

fail:
  ori   a0, gp, 1
  slli  a0, a0, 1
  ori   a0, a0, 1
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .p2align 2
trap:                                  # an illegal instruction is counted, an ecall goes on in M mode; both behind it
  csrr  t3, mcause
  li    t4, 2
  bne   t3, t4, 1f
  addi  s8, s8, 1
  j     2f
1:
  addi  t3, t3, -8
  li    t4, 3
  bgtu  t3, t4, fail
  li    t4, 0x1800
  csrs  mstatus, t4
2:
  csrr  t3, mepc
  addi  t3, t3, 4
  csrw  mepc, t3
  mret

  .data
  .p2align 12
root:   .fill 512, 8, 0
level1: .fill 512, 8, 0
level0: .fill 512, 8, 0
word:   .dword 0
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
