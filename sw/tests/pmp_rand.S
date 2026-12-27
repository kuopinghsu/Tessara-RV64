# Random physical memory protection, meant to run in lockstep with Spike (it checks nothing itself).
# Each round writes one to four random entries, then makes 16 random accesses to a window of 16 pages and to devices: in U, S or M mode
# or with MPRV, with and without Sv39.  The page tables of the window lie in the window, so walks are denied as well.
# A quarter of the accesses are cache-block operations, which each round allows or forbids to U and S.
# SEED: start of the generator, ROUNDS, LOCKS=1: an entry in 32 is locked
  .option norelax
  .option norvc
  .option arch, +zicbom
  .globl _start
  .equ WIN, 0x80200000                  # pages 0 to 11: data, then "ret" in the upper half; 12 to 15: page tables
  .equ VA1, 0x100000000                 # the window in 4 KiB pages
  .equ VA2, 0x100200000                 # ... in a 2 MiB page
#ifndef ROUNDS
#define ROUNDS 250
#endif
.macro rnd                              # s0: next random number (xorshift)
  slli  t0, s0, 13
  xor   s0, s0, t0
  srli  t0, s0, 7
  xor   s0, s0, t0
  slli  t0, s0, 17
  xor   s0, s0, t0
.endm
.macro bits rd, pos, mask
  srli  \rd, s0, \pos
  andi  \rd, \rd, \mask
.endm
  .text
_start:
  la    t0, trap
  csrw  mtvec, t0
  li    s0, SEED * 0x9e3779b97f4a7c15 + 0x1234567
  li    s1, ROUNDS
  li    s2, WIN
  li    t0, 0x6000
  csrs  mstatus, t0
  li    t0, (0x80000000 >> 2) | 0x1fff  # entry 0: the program and the roots of the page tables, 64 KiB
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  # the window
  mv    t1, s2
  li    t2, WIN + 12 * 4096
  li    t3, 0x0000806700008067
1: li   t4, 256
2: slli t5, t1, 7
  xor   t5, t5, t1
  sd    t5, 0(t1)
  addi  t1, t1, 8
  addi  t4, t4, -1
  bnez  t4, 2b
  li    t4, 256
2: sd   t3, 0(t1)
  addi  t1, t1, 8
  addi  t4, t4, -1
  bnez  t4, 2b
  bltu  t1, t2, 1b
  # page tables: supervisor (pages 12 and 14), user (13 and 15)
.macro tables root, l1, l0, u
  la    t0, \root
  li    t1, 0xcf | \u                   # devices
  sd    t1, 0(t0)
  li    t1, (0x80000000 >> 2) | 0xcf | \u
  sd    t1, 16(t0)
  li    t1, ((WIN + \l1 * 4096) >> 2) | 1
  sd    t1, 32(t0)
  li    t0, WIN + \l1 * 4096
  li    t1, ((WIN + \l0 * 4096) >> 2) | 1
  sd    t1, 0(t0)
  li    t1, (WIN >> 2) | 0xcf | \u
  sd    t1, 8(t0)
  li    t0, WIN + \l0 * 4096
  li    t2, 16
1: sd   t1, 0(t0)
  addi  t1, t1, 0x400
  addi  t0, t0, 8
  addi  t2, t2, -1
  bnez  t2, 1b
.endm
  tables roots, 12, 14, 0
  tables rootu, 13, 15, 0x10
  fence.i
  sfence.vma

  # ================================================================= a round
round:
  li    t0, 0x20000
  csrc  mstatus, t0                     # MPRV off
  addi  s1, s1, -1
  beqz  s1, finish
  rnd
  bits  s7, 60, 3                       # entries to write, minus one
entry:
  rnd
  bits  a1, 3, 15                       # which one, not 0
  bnez  a1, 1f
  li    a1, 15
1: bits t1, 10, 7                       # kind of address
  bits  t2, 14, 15                      # page
  slli  t3, t2, 12
  add   t3, t3, s2
  srli  t3, t3, 2
  bits  t4, 20, 0x3ff                   # bits that must not matter
  li    t5, 2
  bgeu  t1, t5, 1f
  or    a0, t3, t4                      # 0, 1: border of a TOR region
  j     5f
1: li   t5, 5
  bgeu  t1, t5, 1f
  bits  t5, 32, 7                       # 2, 3, 4: NAPOT, 4 to 64 KiB (to 512 KiB in one case of 8)
  li    t6, 5
  bltu  t5, t6, 2f
  addi  t5, t5, -5
2: addi t5, t5, 9
  li    t6, 1
  sll   t6, t6, t5                      # bit that ends the ones
  slli  a0, t6, 1
  addi  a0, a0, -1
  not   a0, a0
  and   a0, a0, t3
  addi  t6, t6, -1
  andi  t4, t4, 0x1ff
  xor   t6, t6, t4
  or    a0, a0, t6
  j     5f
1: bne  t1, t5, 1f
  li    a0, (0x10000000 >> 2) | 0x1ff   # 5: a device
  bits  t5, 33, 1
  beqz  t5, 5f
  li    a0, (0x0200b000 >> 2) | 0x1ff
  j     5f
1: mv   a0, s0                          # 6: anything
  li    t5, 6
  beq   t1, t5, 5f
  bits  a0, 34, 1                       # 7: zero or all ones
  neg   a0, a0
5: bits t6, 35, 7                       # sometimes only one of the two registers is written
  beqz  t6, 6f
  la    t0, wadr
  slli  t1, a1, 3
  add   t0, t0, t1
  jalr  t0
  mv    a2, a0                          # the old value
6: li   t5, 1
  beq   t6, t5, 9f
  bits  a0, 40, 0x7f                    # configuration
#if LOCKS
  bits  t5, 50, 31
  bnez  t5, 1f
  ori   a0, a0, 0x80
1:
#endif
  andi  t1, a1, 7
  slli  t1, t1, 3
  sll   a0, a0, t1
  li    t2, 0xff
  sll   t2, t2, t1
  bits  t3, 56, 3                       # set bits, clear bits, or write all
  li    t4, 8
  bgeu  a1, t4, 2f
  beqz  t3, 1f
  csrr  t5, pmpcfg0
  not   t2, t2
  and   t5, t5, t2
  or    a0, a0, t5
  csrrw a2, pmpcfg0, a0
  j     3f
1: csrrs a2, pmpcfg0, a0
  j     3f
2: beqz t3, 1f
  csrrc a2, pmpcfg2, t2
  csrrs a2, pmpcfg2, a0
  j     3f
1: csrrs a2, pmpcfg2, a0
3: csrr a2, pmpcfg0
  csrr  a2, pmpcfg2
9: addi s7, s7, -1
  bgez  s7, entry
  csrr  a2, pmpaddr0
  csrr  a2, pmpaddr1
  csrr  a2, pmpaddr8
  csrr  a2, pmpaddr15

  # ---- mode: s3 translation of data, s5 of fetches
  rnd
  bits  t1, 4, 3                        # 0 U, 1 S, 2 M, 3 M with MPRV
  bits  s3, 8, 1
  bits  t2, 12, 1                       # with MPRV: mode of the data
  mv    s5, s3
  mv    t3, t1
  mv    t4, t1                          # mode that chooses the page table
  li    t5, 2
  bltu  t1, t5, 1f
  li    s5, 0
  li    t3, 3
  mv    t4, t2
  bne   t1, t5, 1f
  li    s3, 0
1: csrw satp, x0
  mv    s6, t3                          # an invalidate of machine mode would lose stores: it is made a flush there; in the
  bits  t0, 16, 0x50                    # other modes the hardware has to do that, because of menvcfg.CBIE = 1
  bits  t5, 24, 3
  beqz  t5, 2f
  li    t0, 0x50                        # mostly everything is allowed
2: csrw menvcfg, t0
  csrr  a2, menvcfg
  bits  t0, 32, 0x7f
  beqz  t5, 2f
  ori   t0, t0, 0x50
2: csrw senvcfg, t0
  csrr  a2, senvcfg
  beqz  s3, 1f
  la    t0, roots
  li    t6, (8 << 60) | (1 << 44)
  bnez  t4, 2f
  la    t0, rootu
  li    t6, (8 << 60) | (2 << 44)
2: srli t0, t0, 12
  or    t0, t0, t6
  csrw  satp, t0
1: li   s4, 16
  li    t0, 0x1800
  csrc  mstatus, t0
  slli  t0, t3, 11
  csrs  mstatus, t0
  la    t0, access
  csrw  mepc, t0
  li    t5, 3
  bne   t1, t5, 1f
  li    t0, 0x1800                      # stay in machine mode, data as in mode t4
  csrc  mstatus, t0
  slli  t0, t4, 11
  li    t2, 0x20000
  or    t0, t0, t2
  csrs  mstatus, t0
  j     access
1: mret

  .align 3
wadr:                                   # write pmpaddr[a1]
  csrrw a0, pmpaddr0, x0
  ret
  .irp n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
  csrrw a0, pmpaddr\n, a0
  ret
  .endr

  # ============================================== 16 accesses, in any mode
access:
  rnd
  bits  t1, 50, 15                      # kind
  bits  t2, 5, 15                       # page
  li    t3, 5
  bltu  t1, t3, 1f
  li    t3, 12                          # only loads may touch the page tables
  bltu  t2, t3, 1f
  addi  t2, t2, -8
1: slli t2, t2, 12
  bits  t3, 20, 0x7f8
  add   t2, t2, t3
  li    t4, 13
  mv    t5, s3
  bltu  t1, t4, 1f
  mv    t5, s5
1: mv   t6, s2                          # base: physical, or one of the two windows
  beqz  t5, 2f
  bits  t3, 40, 3
  beqz  t3, 2f
  li    t6, VA1
  addi  t3, t3, -1
  beqz  t3, 2f
  li    t6, VA2
2: add  t2, t2, t6
  bits  t0, 55, 3
  beqz  t0, block
  la    t0, kinds
  slli  t1, t1, 3
  add   t0, t0, t1
  jr    t0
  .align 3
kinds:
  ld    a0, 0(t2)
  j     next
  lw    a0, 4(t2)
  j     next
  lbu   a0, 3(t2)
  j     next
  lhu   a0, 6(t2)
  j     next
  fld   f0, 0(t2)
  j     next
  sd    s0, 0(t2)
  j     next
  sw    s0, 4(t2)
  j     next
  sb    s0, 5(t2)
  j     next
  fsd   f0, 0(t2)
  j     next
  amoadd.d a0, s0, (t2)
  j     next
  amoswap.w a0, s0, (t2)
  j     next
  lr.d  a0, (t2)
  j     next
  sc.d  a0, s0, (t2)
  j     next
  j     jump
  nop
  j     jump
  nop
  li    t0, 0x10000                     # a device
  bits  t3, 30, 3
  slli  t0, t0, 12
  beqz  t3, 1f
  addi  t3, t3, -1
  beqz  t3, 2f
  li    t0, 0x200b800
  ld    a0, 0x7f8(t0)
  j     next
1: sb   s0, 7(t0)
  j     next
2: lbu  a0, 7(t0)
  j     next
block:                                  # any address in the line, or a device
  bits  t0, 30, 63
  add   t2, t2, t0
  bnez  t0, 1f
  li    t2, 0x10000007
1: bits t0, 57, 3
  beqz  t0, 1f
  addi  t0, t0, -1
  beqz  t0, 2f
  li    t0, 3
  beq   s6, t0, 2f
  cbo.inval (t2)
  j     next
1: cbo.clean (t2)
  j     next
2: cbo.flush (t2)
  j     next
jump:
  li    t0, 0x7fc
  srli  t3, s0, 20
  and   t3, t3, t0
  li    t0, 0xfffffffffffff800
  and   t2, t2, t0
  add   t2, t2, t3
  sub   t2, t2, t0
  jalr  t2
next:
  addi  s4, s4, -1
  bnez  s4, access
  ecall

  .align 4
trap:
  csrr  t5, mcause
  csrr  t6, mtval
  li    t4, 11
  beq   t5, t4, round
  addi  t4, t5, -8
  li    t3, 2
  bltu  t4, t3, round
  li    t4, 1
  beq   t5, t4, 1f
  csrr  t4, mepc                        # step over the access
  addi  t4, t4, 4
  csrw  mepc, t4
  mret
1: csrw mepc, ra                        # a jump: back to its caller
  mret

finish:
  csrw  satp, x0
  li    t1, 1
  la    t0, tohost
  sd    t1, 0(t0)
9: j    9b

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
  .data
  .align 12
roots: .fill 512, 8, 0
rootu: .fill 512, 8, 0
