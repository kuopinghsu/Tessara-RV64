# The bus answers every read of the cache line at 0x80100000 with an error (simulator option --errline 0x80100000).
# Loads, LR, AMO and page table reads take an access fault with the right cause and address; a store that needs the line is
# lost, but nothing waits for it for ever; the other lines are not touched.  A load from a device that does not exist has an access
# fault, too.  Without --cosim: Spike knows no bus errors.
# Three rounds with 0, 16 and 7 masked bits: the addresses have tags, mtval has none.
  .option norelax
  .globl _start
  .section .text.init, "ax"

  .macro try cause, tval, op:vararg          # \op has to fault
  li    s1, \cause
  li    s2, \tval
  li    s3, 0
  la    s4, 1f
  \op
  j     fail
1:
  beqz  s3, fail
  addi  gp, gp, 2
  .endm
  .macro smode                               # loads and stores as in S mode, until the next trap
  li    t0, 0x20800
  csrs  mstatus, t0
  .endm

_start:
  li    gp, 3                                # number of the test, for the exit code
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    a5, 0x80100040                       # the next line is good
  li    a6, 0x1234567
  sd    a6, 0(a5)
  la    s7, root                             # 1 GiB with devices, in both halves of the virtual addresses
  li    t0, 0xc7
  sd    t0, 8(s7)
  addi  t1, s7, 2047
  sd    t0, 511 * 8 - 2047(t1)
  la    s6, rounds
again:
  ld    t0, 0(s6)                            # PMM of M and S mode
  ld    t1, 8(s6)                            # tag
  csrw  mseccfg, t0
  csrw  menvcfg, t0
  li    a0, 0x80100000
  xor   a0, a0, t1
  addi  a2, a0, 24
  li    a4, 0x40000008
  xor   a4, a4, t1
  li    a3, 0x30000008
  xor   a3, a3, t1
  li    a7, 0xfffffffff0000008
  xor   a7, a7, t1
  try   5, 0x30000008, ld a1, 0(a3)
  try   5, 0x3000000c, lw x0, 4(a3)
  try   5, 0x80100000, ld a1, 0(a0)
  try   5, 0x80100018, lr.d a1, (a2)
  try   7, 0x80100018, amoadd.d a1, a6, (a2)
  try   7, 0x80100018, amoswap.w x0, a6, (a2)
  try   5, 0x80100018, lr.w x0, (a2)
  fence
  # stores: lost, but the program goes on
  sd    a6, 0(a0)
  fence
  addi  gp, gp, 2
  sb    a6, 9(a0)
  sd    a6, 8(a5)
  sw    a6, 20(a0)
  sd    a6, 32(a0)
  ld    a1, 8(a5)
  bne   a1, a6, fail
  fence
  addi  gp, gp, 2
  # many of them, more than the write buffer has entries, with good ones in between
  li    t0, 0
2:
  andi  t1, t0, 56
  add   t2, a0, t1
  add   t3, a5, t1
  sd    t0, 0(t2)
  sd    t0, 0(t3)
  addi  t0, t0, 8
  li    t1, 256
  bne   t0, t1, 2b
  fence.i
  li    t0, 192
3:
  andi  t1, t0, 56
  add   t3, a5, t1
  ld    t2, 0(t3)
  bne   t2, t0, fail
  addi  t0, t0, 8
  li    t1, 256
  bne   t0, t1, 3b
  addi  gp, gp, 2
  # SC to the bad line: there is no reservation
  sc.d  a1, a6, (a2)
  beqz  a1, fail
  # an atomic instruction on the good line still works
  sd    x0, 0(a5)
  amoadd.d a1, a6, (a5)
  ld    a1, 0(a5)
  bne   a1, a6, fail
  addi  gp, gp, 2
  # instruction fetch
  li    s1, 1
  li    s2, 0x80100000
  li    s3, 0
  la    s4, 1f
  jr    s2
1:
  beqz  s3, fail
  addi  gp, gp, 2
  # page tables in the bad line: load page faults become access faults
  li    t0, (8 << 60) | 0x80100
  csrw  satp, t0
  sfence.vma
  li    t0, 0x1800
  csrc  mstatus, t0
  smode
  try   5, 0x40000008, ld a1, 0(a4)
  smode
  try   7, 0x40000008, sd a1, 0(a4)
  # the device again, now as a virtual address
  li    t0, 8 << 60
  srli  t1, s7, 12
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  li    t0, 0x40000000
  add   a3, a3, t0
  smode
  try   5, 0x70000008, ld a1, 0(a3)
  smode
  try   5, 0xfffffffff0000008, ld a1, 0(a7)
  smode
  try   5, 0xfffffffff000000a, lhu a1, 2(a7)
  csrw  satp, x0
  addi  s6, s6, 16
  li    gp, 3
  la    t0, rounds_end
  bne   s6, t0, again
  li    gp, 1
fail:
  li    t0, 0x20000
  csrc  mstatus, t0
  la    t0, tohost
  sd    gp, 0(t0)
1:
  j     1b

  .p2align 2
trap:
  csrr  t0, mcause
  bne   t0, s1, fail
  csrr  t0, mtval
  bne   t0, s2, fail
  li    s3, 1
  li    t0, 0x20000                          # MPRV off, back to M mode
  csrc  mstatus, t0
  li    t0, 0x1800
  csrs  mstatus, t0
  csrw  mepc, s4
  mret

  .data
  .p2align 12
root:
  .fill 512, 8, 0
rounds:
  .dword 0, 0, 3 << 32, 0xa5a5 << 48, 2 << 32, 0x5a00 << 48
rounds_end:
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
