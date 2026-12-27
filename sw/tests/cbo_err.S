# Which cache-block operations are allowed and which fault: every combination of menvcfg and senvcfg in M, S and U mode, pages
# and PMP regions with all kinds of permissions, MXR, SUM and MPRV, page faults of the walk.  In lockstep with Spike; the
# invalidates only hit lines without stores, because Spike has no cache that could lose them.
  .option norelax
  .option norvc
  .option arch, +zicbom
  .globl _start
  .section .text.init, "ax"
  .equ PG, 0x80400000                        # physical pages 0 to 15
  .equ VA, 0x100000000                       # the same pages by 4 KiB translations
  .macro three                               # all operations on (a0), and one that is not aligned
  cbo.clean (a0)
  cbo.flush (a0)
  cbo.inval (a0)
  addi  a1, a0, 0x7f
  cbo.clean (a1)
  cbo.inval (a1)
  ld    a2, 0(a0)                            # for comparison: what a load and a store may do there
  .word 0x0040200f | (10 << 15)              # cbo.zero: Zicboz is not there
  .word 0x0010200f | (10 << 15) | (1 << 7)   # cbo.clean with rd = x1
  .word 0x0030200f | (10 << 15)              # operation 3
  .endm
_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, (0x80000000 >> 2) | 0x7ffff      # 0: program and page tables, 4 MiB; locked for nobody
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, -1                               # 15: the rest
  csrw  pmpaddr15, t0
  li    t0, 0x1f << 56
  csrw  pmpcfg2, t0
  # page tables: gigapage 0 (devices), 2 (memory, for S), 3 (memory, for U); 4 in 4 KiB pages
  la    t0, root
  li    t1, 0xc7
  sd    t1, 0(t0)
  li    t1, (0x80000000 >> 2) | 0xcf
  sd    t1, 16(t0)
  li    t1, (0x80000000 >> 2) | 0xdf
  sd    t1, 24(t0)
  la    t1, l1
  srli  t1, t1, 2
  ori   t1, t1, 1
  sd    t1, 32(t0)
  la    t2, l0
  srli  t2, t2, 2
  ori   t2, t2, 1
  la    t1, l1
  sd    t2, 0(t1)
  la    t1, l0
  li    t2, PG >> 2
  .irp  f, 0xc3, 0xc7, 0xc9, 0xcb, 0xcf, 0xd3, 0xd7, 0xd9, 0xdb, 0xdf, 0x43, 0x83, 0x47, 0xc5, 0xc1, 0x00
  ori   t3, t2, \f                           # R, RW, X, RX, RWX; the same for U; clean, not accessed, not dirty; reserved; no leaf; not valid
  sd    t3, 0(t1)
  addi  t1, t1, 8
  addi  t2, t2, 0x400
  .endr
  la    t0, root
  srli  t0, t0, 12
  li    s1, 8 << 60
  or    s1, s1, t0
  fence
  sfence.vma

  # ---- all permissions of menvcfg and senvcfg, without translation: s2 mode, s3 menvcfg, s4 senvcfg
  li    s3, 0x70
1: li   s4, 0x70
2: li   s2, 3
3: csrw menvcfg, s3
  csrw  senvcfg, s4
  li    a0, PG
  la    s5, blocks
  jal   run
  addi  s2, s2, -1
  li    t0, 2
  bne   s2, t0, 4f
  addi  s2, s2, -1
4: bgez s2, 3b
  addi  s4, s4, -16
  bgez  s4, 2b
  addi  s3, s3, -16
  bgez  s3, 1b

  # ---- pages: SUM and MXR in s6, S, U and M with MPRV
  li    t0, 0x50
  csrw  menvcfg, t0
  csrw  senvcfg, t0
  csrw  satp, s1
  sfence.vma
  li    s6, 0
1: slli t0, s6, 18
  li    t1, 0xc0000
  csrc  mstatus, t1
  csrs  mstatus, t0
  li    s2, 3
2: li   s7, 0
3: slli a0, s7, 12
  li    t0, VA
  add   a0, a0, t0
  la    s5, blocks
  jal   run
  addi  s7, s7, 1
  li    t0, 16
  bne   s7, t0, 3b
  li    a0, 0x140000000                      # no gigapage
  jal   run
  li    a0, 0x5555555555555555               # no address of Sv39
  jal   run
  addi  s2, s2, -1
  li    t0, 2
  bne   s2, t0, 4f
  addi  s2, s2, -1
4: bgez s2, 2b
  addi  s6, s6, 1
  li    t0, 4
  bne   s6, t0, 1b

  # ---- PMP: entry 1 has the page, with all permissions, locked in the end; bare, and with translation
  csrw  satp, x0
  li    t0, (PG >> 2) | 0x1ff
  csrw  pmpaddr1, t0
  li    s6, 0x18                             # NAPOT, permissions 0 to 7, then the same locked entry 2
1: slli t0, s6, 8
  ori   t0, t0, 0x1f
  csrw  pmpcfg0, t0
  li    s2, 3
2: la   s5, blocks
  csrw  satp, x0
  li    a0, PG
  jal   run
  csrw  satp, s1
  sfence.vma
  li    a0, VA                               # page 0: read only by its page table entry
  jal   run
  addi  s2, s2, -1
  li    t0, 2
  bne   s2, t0, 3f
  addi  s2, s2, -1
3: bgez s2, 2b
  addi  s6, s6, 1
  li    t0, 0x20
  bne   s6, t0, 1b
  # locked entries bind machine mode, too: entries 2 to 5 are pages 4 to 7 without, with R, RW and X
  csrw  satp, x0
  .irp  k, 2, 3, 4, 5
  li    t0, ((PG + (\k + 2) * 4096) >> 2) | 0x1ff
  csrw  pmpaddr\k, t0
  .endr
  li    t0, 0x00009c9b99980000
  csrs  pmpcfg0, t0
  li    s2, 3
1: li   s7, 4
2: slli a0, s7, 12
  li    t0, PG
  add   a0, a0, t0
  la    s5, blocks
  jal   run
  addi  s7, s7, 1
  li    t0, 8
  bne   s7, t0, 2b
  addi  s2, s2, -1
  bgez  s2, 1b
  li    a0, 1
  la    t0, tohost
3: sd   a0, 0(t0)
  j     3b

run:                                         # the program at s5 in mode s2 (2: M with MPRV and the rights of S); returns to ra
  li    t0, 0x21800
  csrc  mstatus, t0
  li    t1, 2
  beq   s2, t1, 2f
  slli  t0, s2, 11
  csrs  mstatus, t0
  mv    t2, s5
  li    t0, 1
  bgeu  s2, t0, 1f
  csrr  t0, satp                             # U: the program at its other address
  beqz  t0, 1f
  li    t0, 0x40000000
  add   t2, t2, t0
1: csrw mepc, t2
  mret
2: li   t0, 0x20800
  csrs  mstatus, t0
  jr    s5
  .balign 8
blocks:
  three
  li    a7, 1
  ecall

  .balign 4
trap:
  li    t1, 0x20000                          # MPRV off
  csrc  mstatus, t1
  csrr  t0, mcause
  li    t1, 8
  bltu  t0, t1, 1f
  li    t1, 12
  bgeu  t0, t1, 1f
  li    t0, 0x1800
  csrs  mstatus, t0
  jr    ra
1: csrr t0, mepc
  addi  t0, t0, 4
  csrw  mepc, t0
  li    t1, 2
  bne   s2, t1, 1f
  li    t1, 0x1800                           # it was in machine mode with MPRV and MPP = S
  csrc  mstatus, t1
  li    t1, 0x20800
  csrs  mstatus, t1
  jr    t0
1: mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
root: .fill 512, 8, 0
l1: .fill 512, 8, 0
l0: .fill 512, 8, 0
