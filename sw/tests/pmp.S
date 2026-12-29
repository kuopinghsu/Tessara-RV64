# Physical memory protection: registers, regions, priority, locks, page tables, atomics.
# Every access that must fault is followed by a check of mcause; one that must not fault finds the marker still there.
# Regions of the core are multiples of 4 KiB.
  .option norelax
  .option norvc
  .globl _start
  .equ R, 1
  .equ W, 2
  .equ X, 4
  .equ TOR, 0x08
  .equ NAPOT, 0x18
  .equ LOCK, 0x80
  .equ P, 0x80400000                    # test pages, outside of the program
  .equ NONE, 99

# run "op" in mode \mode (0 U, 1 S, 3 M) and compare the cause of its trap, NONE if there must not be one
.macro try mode, cause, op:vararg
  li    s11, NONE
  la    s10, 8f
  la    t0, 7f
  csrw  mepc, t0
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, (\mode) << 11
  csrs  mstatus, t0
  mret
7: \op
  ecall
8: addi s9, s9, 1                       # number of the check, for the log
  li    t0, \cause
  bne   s11, t0, fail
.endm
.macro cfg0 a, b=0, c=0, d=0            # entries 0 to 3; entry 7 opens the program for all modes
  li    t0, (\a) | ((\b) << 8) | ((\c) << 16) | ((\d) << 24) | ((NAPOT|R|W|X) << 56)
  csrw  pmpcfg0, t0
.endm
.macro addr n, v:vararg
  li    t0, \v
  csrw  pmpaddr\n, t0
.endm
.macro expect csr, v:vararg
  addi  s9, s9, 1
  csrr  t0, \csr
  li    t1, \v
  bne   t0, t1, fail
.endm

  .text
_start:
  la    t0, trap
  csrw  mtvec, t0
  li    s9, 0
  li    a1, P
  li    a2, P + 0x1000
  li    t0, 0x00008067                  # ret, in all test pages
  sw    t0, 0(a1)
  sw    t0, 0(a2)
  li    t1, 0x2000
  add   t2, a1, t1
  sw    t0, 0(t2)
  add   t2, a2, t1
  sw    t0, 0(t2)
  li    a5, P + 0x6000                  # and in every second line of another page
  li    s7, P + 0x7000
  mv    t2, a5
1: sw   t0, 0(t2)
  addi  t2, t2, 128
  bltu  t2, s7, 1b
  fence.i

  # ---------------------------------------------------------- after reset
  expect pmpcfg0, 0
  expect pmpaddr0, 0
  try   1, 1, nop                       # no entry matches: only machine mode may do anything
  try   0, 1, nop
  try   3, NONE, lw a0, 0(a1)

  # ---------------------------------------------------------- registers
  addr  0, -1
  expect pmpaddr0, 0x3ffffffc00         # 40-bit addresses, 4 KiB granularity
  cfg0  NAPOT|R
  expect pmpaddr0, 0x3fffffffff
  cfg0  TOR|R
  expect pmpaddr0, 0x3ffffffc00
  cfg0  0x10|R                          # NA4 does not exist
  expect pmpcfg0, NAPOT|R | ((NAPOT|R|W|X) << 56)
  cfg0  W|X, 0x60|R|W                   # no writes without reads; reserved bits are zero
  expect pmpcfg0, X | ((R|W) << 8) | ((NAPOT|R|W|X) << 56)
  expect pmpcfg2, 0
  expect pmpcfg14, 0                    # entries 16 to 63 are read-only zero
  li    t0, -1
  csrw  pmpaddr63, t0
  csrw  pmpcfg4, t0
  expect pmpaddr63, 0
  expect pmpcfg4, 0
  try   3, 2, csrr a0, pmpcfg1          # does not exist with 64 bits
  cfg0  0
  addr  7, (0x80000000 >> 2) | 0x1fff   # the first 64 KiB: this program
  try   1, 2, csrr a0, pmpcfg0
  try   0, 2, csrw pmpaddr0, x0

  # ---------------------------------------------------------- NAPOT and TOR
  try   1, 5, lw a0, 0(a1)
  try   1, 7, sw a0, 8(a1)
  try   0, 1, jalr a1
  addr  0, (P >> 2) | 0x1ff             # one page
  cfg0  NAPOT|R
  try   1, NONE, lw a0, 0(a1)
  try   0, NONE, ld a0, 0x7f8(a1)
  try   0, 5, lw a0, 0(a2)
  try   1, 7, sw a0, 8(a1)
  try   1, 1, jalr a1
  cfg0  NAPOT|R|W
  try   0, NONE, sw a0, 8(a1)
  cfg0  NAPOT|X
  try   0, NONE, jalr a1
  try   0, 5, lbu a0, 0(a1)
  addr  0, (P >> 2) | 0x3ff             # two pages
  cfg0  NAPOT|R|X
  try   1, NONE, lw a0, 0(a2)
  try   1, NONE, jalr a2
  li    a3, P + 0x2000
  try   1, 5, lw a0, 0(a3)
  addr  0, (P + 0x1000) >> 2
  addr  1, (P + 0x3000) >> 2
  cfg0  0, TOR|R                        # an entry that is off still is the lower bound
  try   1, 5, lw a0, 0(a1)
  try   1, NONE, lw a0, 0(a2)
  try   1, NONE, lw a0, 0(a3)
  li    a4, P + 0x3000
  try   1, 5, lw a0, 0(a4)
  addr  0, (P + 0x3000) >> 2            # empty range
  try   1, 5, lw a0, 0(a2)
  cfg0  TOR|R|X                         # from 0 on, so it has the program in it
  try   1, NONE, lw a0, 0(a2)

  # ---------------------------------------------------------- the first match decides
  addr  0, (P >> 2) | 0x1ff
  addr  1, (P >> 2) | 0x7ff
  cfg0  NAPOT, NAPOT|R|W|X
  try   1, 5, lw a0, 0(a1)
  try   1, 1, jalr a1
  try   1, NONE, lw a0, 0(a2)
  try   3, NONE, sw x0, 8(a1)
  li    t0, 0x20800                     # MPRV with the mode of S in machine mode
  csrs  mstatus, t0
  li    s11, NONE
  la    s10, 1f
  lw    a0, 0(a1)
1: li   t0, 0x20000
  csrc  mstatus, t0
  li    t0, 5
  bne   s11, t0, fail

  # ---------------------------------------------------------- data that are near: store queue, write buffer, cache
  cfg0  NAPOT|R|W, NAPOT|R|W|X
  li    a0, 0x1234
  .rept 8
  sd    a0, 16(a1)
  ld    a0, 16(a1)
  .endr
  cfg0  NAPOT|X, NAPOT|R|W|X
  try   0, 5, ld a0, 16(a1)
  li    t0, 0x1234
  bne   a0, t0, fail

  # ---------------------------------------------------------- atomics
  cfg0  NAPOT|R, NAPOT|R|W|X
  addi  a5, a1, 32
  try   0, NONE, lr.w a0, (a5)
  try   0, 7, sc.w a0, x0, (a5)
  try   0, 7, amoadd.d a0, x0, (a5)
  cfg0  NAPOT|X, NAPOT|R|W|X
  try   0, 5, lr.d a0, (a5)
  try   0, 7, amoswap.w a0, x0, (a5)
  cfg0  NAPOT|R|W, NAPOT|R|W|X
  try   0, NONE, amoadd.d a0, x0, (a5)

  # ---------------------------------------------------------- page tables: P is the root, P + 4 KiB the next level
  addi  t2, a1, 0x100                   # 0x8000_0000: the program and the pages, one gigapage
  li    t0, (0x80000000 >> 2) | 0xcf
  li    t1, P + 16
  sd    t0, 0(t1)
  li    t0, ((P + 0x1000) >> 2) | 1     # 0x1_0000_0000: 2 MiB page at P
  li    t1, P + 32
  sd    t0, 0(t1)
  li    t0, (P >> 2) | 0xcf
  sd    t0, 0(a2)
  li    t0, (8 << 60) | (P >> 12)
  csrw  satp, t0
  sfence.vma
  li    a5, 0x100002000                 # P + 0x2000
  addr  0, (P >> 2) | 0x1ff
  addr  1, (P >> 2) | 0x7ff
  cfg0  NAPOT|R, NAPOT|R|X              # reading the tables is enough
  try   1, NONE, lw a0, 0(a5)
  try   1, NONE, jalr a5
  try   1, 7, sw a0, 0(a5)
  addr  2, ((P + 0x1000) >> 2) | 0x1ff
  csrr  t0, pmpcfg0                     # now without the second level: entry 0 takes its page
  addr  0, ((P + 0x1000) >> 2) | 0x1ff
  cfg0  NAPOT|X, NAPOT|R|W|X
  try   1, 5, lw a0, 0(a5)              # no fence needed
  try   1, 7, sw a0, 8(a5)
  try   1, 7, amoadd.w a0, x0, (a5)
  try   1, 1, jalr a5
  li    a4, P + 0x2000
  try   1, NONE, lw a0, 0(a4)           # the gigapage does not need that table
  addr  0, (P >> 2) | 0x1ff             # without the root nothing works, not even the next instruction
  cfg0  NAPOT|W, NAPOT|R|W|X
  try   1, 1, nop
  cfg0  0, NAPOT|R|W|X
  try   1, NONE, lw a0, 0(a5)
  csrw  satp, x0
  sfence.vma

  # ---------------------------------------------------------- locks: they hold for machine mode and until reset
  li    a3, P + 0x2000
  jalr  a3                              # the page is in the instruction cache
  lw    a0, 0(a3)                       # ... and in the data cache
  addr  2, ((P + 0x2000) >> 2) | 0x1ff
  cfg0  0, NAPOT|R|W|X, NAPOT|LOCK|R
  try   3, NONE, lw a0, 0(a3)           # entry 1 comes first
  cfg0  0, 0, NAPOT|LOCK|R
  try   3, NONE, lw a0, 0(a3)
  try   3, 7, sw a0, 8(a3)
  try   3, 7, amoadd.w a0, x0, (a3)
  try   3, 1, jalr a3
  try   3, NONE, jalr a1
  addr  2, 0                            # both registers are locked
  cfg0  0, 0, 0
  expect pmpaddr2, ((P + 0x2000) >> 2) | 0x1ff
  expect pmpcfg0, ((NAPOT|LOCK|R) << 16) | ((NAPOT|R|W|X) << 56)
  addr  4, (P + 0x3000) >> 2            # a locked TOR entry holds the address below it, too
  addr  5, (P + 0x4000) >> 2
  li    t0, (TOR|LOCK) << 40
  csrs  pmpcfg0, t0
  addr  4, 0
  addr  5, 0
  expect pmpaddr4, (P + 0x3000) >> 2
  expect pmpaddr5, (P + 0x4000) >> 2
  li    a4, P + 0x3000
  try   3, 5, lw a0, 0(a4)
  li    t0, 0x20800                     # with MPRV the access is one of S mode, and still not allowed
  csrs  mstatus, t0
  li    s11, NONE
  la    s10, 1f
  sw    a0, 0(a4)
1: li   t0, 0x20000
  csrc  mstatus, t0
  li    t0, 7
  bne   s11, t0, fail

  # ---------------------------------------------------------- the last entry
  li    t0, (NAPOT|R|LOCK) << 56
  csrw  pmpcfg2, t0
  addr  15, ((P + 0x5000) >> 2) | 0x1ff # too late, it is locked at address 0: the first page
  expect pmpaddr15, 0x1ff
  li    a4, P + 0x5000
  try   0, 5, lw a0, 0(a4)

  # ---------------------------------------------------------- the refused miss of an instruction leaves nothing behind
  addr  0, ((P + 0x6000) >> 2) | 0x1ff  # each line is not in the cache at first
  li    a5, P + 0x6000
  li    s7, P + 0x7000
  li    s6, 1
1: cfg0 0
  try   1, 1, jal slow
  cfg0  NAPOT|X
  try   1, NONE, jal slow
  addi  a5, a5, 128
  bltu  a5, s7, 1b

  # ---------------------------------------------------------- a load of the wrong path must not trap
  li    a4, P + 0x3000
  li    s8, 20
  .rept 16                              # jumps that nobody has seen before: the core goes on behind each until the division has ended
  div   t1, x0, s8
  la    t2, 2f
  add   t2, t2, t1
  jr    t2
  lw    a0, 0(a4)
2:
  .endr

  li    gp, 1
  j     done
fail:
  slli  gp, s9, 1                       # the check that failed
  ori   gp, gp, 1
  bnez  s9, done
  li    gp, 3
done:
  la    t0, tohost
  sd    gp, 0(t0)
9: j    9b

slow:                                   # jumps to a5, but not before the return from machine mode is done
  div   t1, a5, s6
  .rept 5
  div   t1, t1, s6
  .endr
  jr    t1

  .balign 4
trap:                                   # ends the attempt: back to s10 in machine mode, with the cause in s11
  csrr  t3, mcause
  addi  t4, t3, -8                      # the ecall behind it: no trap
  li    t5, 4
  bltu  t4, t5, 1f
  mv    s11, t3
  csrr  t3, mtval                       # compared with Spike
1: csrw mepc, s10
  li    t3, 0x1800
  csrs  mstatus, t3
  mret

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
