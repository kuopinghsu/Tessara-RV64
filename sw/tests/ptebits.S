# Every bit of a page table entry that is no part of the address, inverted one after the other in a leaf of each size and in a pointer of each
# level: the reserved ones, A and D (the core never sets them), those of Svnapot and Svpbmt where they are not allowed, addresses
# without memory, and large pages with a wrong address.  Each entry is used by a load, a store, an atomic instruction and a fetch,
# in S and in U mode.  Lockstep compares each trap; the numbers of faults at the end come from the rules of the specification.
  .option norelax
  .option norvc
  .option arch, +zicbom
  .globl _start
  .section .text.init, "ax"
  .equ  ROOT, 0x80100000
  .equ  L1, 0x80101000
  .equ  L0, 0x80102000
  .equ  PAGE, 0x80205000               # used through the cache
  .equ  UNC, 0x80206000                # used with the types NC and IO
  .equ  LEAF, 0xcf                     # D A X W R V
  .equ  SMODE, 0x20800                 # mstatus: MPRV and the mode in MPP
  .equ  UMODE, 0x20000

  .macro data op:vararg                # in M mode, translated as in the mode of s11
  li    t0, 0x1800
  csrc  mstatus, t0
  csrs  mstatus, s11
  la    s4, .Lx\@
  li    s1, 0
  \op
.Lx\@:
  jal   s7, count
  .endm
  .macro numbers pf, af, ok            # page faults, access faults, accesses that worked
  li    t0, \pf
  bne   s8, t0, fail
  addi  gp, gp, 2
  li    t0, \af
  bne   s9, t0, fail
  addi  gp, gp, 2
  li    t0, \ok
  bne   s10, t0, fail
  addi  gp, gp, 2
  li    s8, 0
  li    s9, 0
  li    s10, 0
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, 0x73                       # both pages have an ecall at the start
  li    t1, PAGE
  sw    t0, 0(t1)
  li    t1, UNC
  sw    t0, 0(t1)
  sd    x0, 64(t1)
  cbo.flush (t1)
  addi  t1, t1, 64
  cbo.flush (t1)
  fence.i
  li    t0, (8 << 60) | (ROOT >> 12)
  csrw  satp, t0
  li    s8, 0
  li    s9, 0
  li    s10, 0
  li    s11, SMODE
  la    s3, masks_s
  jal   s0, entries
  li    s11, UMODE
  la    s3, masks_u
  jal   s0, entries
  numbers 670, 480, 178
  # memory types: without PBMTE every one is a fault, with it NC and IO work in a leaf
  li    s11, SMODE
  la    s3, masks_t
  jal   s0, entries
  li    t0, 1 << 62
  csrs  menvcfg, t0
  jal   s0, entries
  numbers 72, 0, 18
  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

entries:                               # each entry of the table with each mask of the list s3
  la    s5, slots
1:
  jal   s7, good
  jal   s7, write
  addi  s5, s5, 56
  ld    t0, 0(s5)
  bnez  t0, 1b
  la    s5, slots
2:
  mv    s6, s3
3:
  jal   s7, good
  ld    t0, 0(s6)
  beqz  t0, 4f
  xor   a0, a0, t0
  jal   s2, use
  addi  s6, s6, 8
  j     3b
4:
  la    t0, masks_s                    # large pages: each bit of the address that has to be zero
  bne   s3, t0, 6f
  ld    a4, 32(s5)
  li    a5, 1 << 10
5:
  beqz  a4, 6f
  jal   s7, good
  xor   a0, a0, a5
  jal   s2, use
  slli  a5, a5, 1
  addi  a4, a4, -1
  j     5b
6:
  jal   s7, good
  jal   s7, write
  addi  s5, s5, 56
  ld    t0, 0(s5)
  bnez  t0, 2b
  jr    s0

good:                                  # a0: the value of the entry s5 that works in the mode s11
  ld    a0, 16(s5)
  andi  t0, a0, 2
  beqz  t0, 1f
  li    t0, UMODE
  bne   s11, t0, 1f
  ori   a0, a0, 0x10
1:
  jr    s7
write:                                 # a0 to the entry s5 and its copies
  ld    a2, 0(s5)
  ld    a3, 8(s5)
1:
  sd    a0, 0(a2)
  addi  a2, a2, 8
  addi  a3, a3, -1
  bnez  a3, 1b
  sfence.vma
  jr    s7
use:                                   # with the value a0; memory types: another page, no atomics
  ld    a1, 24(s5)
  la    t0, masks_t
  bne   s3, t0, 1f
  ld    t0, 40(s5)
  xor   a0, a0, t0
  ld    t0, 48(s5)
  xor   a1, a1, t0
1:
  jal   s7, write
  data  ld t1, 64(a1)
  data  sd a1, 64(a1)
  la    t0, masks_t
  beq   s3, t0, 2f
  addi  a2, a1, 72
  data  amoadd.d t1, a1, (a2)
2:
  li    t0, 0x1800
  csrc  mstatus, t0
  csrs  mstatus, s11
  la    s4, 3f
  csrw  mepc, a1
  mret
3:
  jal   s7, count
  jr    s2

count:                                 # s1: 0 or the cause of the trap
  li    t0, 0x20000
  csrc  mstatus, t0
  li    t0, (1 << 12) | (1 << 13) | (1 << 15)
  srl   t0, t0, s1
  andi  t0, t0, 1
  add   s8, s8, t0
  li    t1, (1 << 1) | (1 << 5) | (1 << 7)
  srl   t1, t1, s1
  andi  t1, t1, 1
  add   s9, s9, t1
  li    t2, (1 << 0) | (1 << 8) | (1 << 9)
  srl   t2, t2, s1
  andi  t2, t2, 1
  add   s10, s10, t2
  or    t0, t0, t1
  or    t0, t0, t2
  beqz  t0, fail                       # another cause
  jr    s7

  .balign 4
trap:                                  # on at s4 in M mode
  csrr  s1, mcause
  li    t5, 0x1800
  csrs  mstatus, t5
  csrw  mepc, s4
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 8
slots:                                 # entry, copies, value, address, bits of a large page; for memory types changes of value and address
  .dword L0, 16, (PAGE >> 2) | LEAF, 0x140405000, 0, 3 << 10, 0
  .dword L1 + 1 * 8, 1, (0x80200000 >> 2) | LEAF, 0x140205000, 9, 0, 0x3000
  .dword L1 + 2 * 8, 1, (L0 >> 2) | 1, 0x140405000, 0, 0, 0
  .dword ROOT + 4 * 8, 1, (0x80000000 >> 2) | LEAF, 0x100205000, 18, 0, 0x3000
  .dword ROOT + 5 * 8, 1, (L1 >> 2) | 1, 0x140405000, 0, 0, 0
  .dword 0
  .macro low
  .irp  b, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9
  .dword 1 << \b
  .endr
  .dword 0x0e, 0x06, 0x0c, 0xc0        # no rights, X only, R only, neither A nor D
  .endm
masks_u:
  low
  .dword 0
masks_s:
  low
  .irp  b, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 63
  .dword 1 << \b
  .endr
  .dword (1 << 63) | (13 << 10), 0     # 64 KiB, the size that is allowed in the last level
masks_t:
  .dword 1 << 61, 2 << 61, 3 << 61, 0
