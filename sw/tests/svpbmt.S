# Svpbmt: a page can say that its memory must not be cached (NC) or is a device (IO).  Checks which entries fault, with menvcfg.PBMTE
# on and off; that stores of every size reach the memory without a cache operation, and that loads see what a DMA device has
# written there; that the cache operations still find the line of the cache through such a page; large pages of this kind; that
# a page keeps its type when its entry has to be read again; that cbo.zero clears the memory and leaves nothing in the cache.
# With OWN (without --cosim: Spike does not look at the type) that atomic operations have an access fault.
  .option norelax
  .option norvc
  .option arch, +zicbom, +zicboz
  .globl _start
  .section .text.init, "ax"
  .equ  VA, 0x40000000
  .equ  PA, 0x80400000                 # virtual page n is physical page n
  .equ  NC, 1 << 61
  .equ  IO, 2 << 61
  .equ  DMA, 0x10001000

  .macro smode
  li    t5, 0x1800
  csrc  mstatus, t5
  li    t5, 0x800
  csrs  mstatus, t5
  la    t5, .Lsmode\@
  csrw  mepc, t5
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
  .macro pte n, bits                   # with its own physical page
  li    t0, ((PA >> 2) + (\n << 10)) | (\bits)
  sd    t0, \n * 8(s8)
  .endm
  .macro copy from, to                 # \from, \to: physical addresses; one line, behind the cache
  li    t0, \from
  sd    t0, 0(s0)
  li    t0, \to
  sd    t0, 8(s0)
  li    t0, 64
  fence
  sd    t0, 16(s0)
  fence
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, 0x2000                     # FS
  csrs  mstatus, t0
  li    s0, DMA
  la    s7, root
  la    t0, level1
  la    s8, level0
  li    t1, 0xc7
  sd    t1, 0(s7)                      # devices
  srli  t1, t0, 2
  ori   t1, t1, 1
  sd    t1, 8(s7)
  li    t1, (0x80000000 >> 2) | 0xcf
  sd    t1, 16(s7)
  srli  t1, s8, 2
  ori   t1, t1, 1
  sd    t1, 0(t0)
  li    t1, NC | (0x80600000 >> 2) | 0xcf
  sd    t1, 16(t0)
  srli  t0, s7, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  pte   0, NC | 0xcf
  pte   1, IO | 0xcf
  pte   2, (3 << 61) | 0xcf
  pte   3, 0xcf
  .irp  n, 16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  li    t0, (1 << 63) | NC | ((PA + 0x18000) >> 2) | 0xcf
  sd    t0, \n * 8(s8)
  .endr
  pte   4, (1 << 60) | 0xcf            # reserved bits
  pte   5, (1 << 54) | 0xcf

  # 1: without PBMTE every type faults
  li    t0, (1 << 7) | (7 << 4)
  csrw  menvcfg, t0
  sfence.vma
  li    a4, VA + 8
  try   13, VA + 8, ld x5, 0(a4)
  li    a4, VA + 0x1008
  try   15, VA + 0x1008, sd x0, 0(a4)
  li    a4, VA + 0x2008
  try   12, VA + 0x2008, jr a4
  li    a4, VA + 0x3008
  smode
  sd    a4, 0(a4)
  machine
  # 2: with it, 3 is reserved, and so is any type in a pointer
  li    t0, (1 << 62) | (1 << 7) | (7 << 4)
  csrw  menvcfg, t0
  csrr  t1, menvcfg
  bne   t0, t1, fail
  sfence.vma
  li    a4, VA + 0x2008
  try   13, VA + 0x2008, ld x5, 0(a4)
  li    a4, VA + 0x4008
  try   13, VA + 0x4008, ld x5, 0(a4)
  li    a4, VA + 0x5008
  try   13, VA + 0x5008, ld x5, 0(a4)
  la    t1, level1
  srli  t0, s8, 2
  li    t2, NC | 1
  or    t0, t0, t2
  sd    t0, 8(t1)
  sfence.vma
  li    a4, VA + 0x203008
  try   13, VA + 0x203008, ld x5, 0(a4)

  li    s6, 4
again:
  # 3: stores of every size, then loads, in pages 0 and 1; the memory has them, the DMA device copies them to page 3
  .macro sizes n
  li    a4, VA + (\n << 12)
  li    a5, 0x1122334455667788
  add   a5, a5, s6
  smode
  sd    a5, 0(a4)
  sw    a5, 8(a4)
  sw    a5, 12(a4)
  sh    a5, 16(a4)
  sh    a5, 18(a4)
  sh    a5, 20(a4)
  sh    a5, 22(a4)
  .irp  o, 24,25,26,27,28,29,30,31
  sb    a5, \o(a4)
  .endr
  fmv.d.x f1, a5
  fsd   f1, 32(a4)
  fsw   f1, 40(a4)
  sw    x0, 44(a4)
  sd    x0, 48(a4)
  sd    a4, 56(a4)
  ld    t1, 0(a4)
  bne   t1, a5, fail
  lwu   t2, 8(a4)
  lw    t3, 12(a4)
  slli  t3, t3, 32
  or    t2, t2, t3
  ld    t1, 8(a4)
  bne   t1, t2, fail
  lhu   t1, 18(a4)
  lh    t2, 20(a4)
  lbu   t3, 25(a4)
  lb    t4, 31(a4)
  fld   f2, 32(a4)
  fmv.x.d t1, f2
  bne   t1, a5, fail
  flw   f2, 40(a4)
  machine
  li    a6, PA + 0x3000                # in the cache, before the copy
  li    t0, 0xee
  sd    t0, 0(a6)
  ld    t1, 0(a6)
  cbo.flush (a6)
  copy  PA + (\n << 12), PA + 0x3000
  ld    t1, 0(a6)
  bne   t1, a5, fail
  li    t2, VA + (\n << 12)
  ld    t1, 56(a6)
  bne   t1, t2, fail
  addi  gp, gp, 2
  # 4: the other way round: the program sees the line of the device at once
  li    t0, 0x4321
  add   t0, t0, s6
  sd    t0, 16(a6)
  cbo.clean (a6)
  smode
  li    a4, VA + (\n << 12)
  ld    t1, 16(a4)
  machine
  copy  PA + 0x3000, PA + (\n << 12)
  smode
  ld    t1, 16(a4)
  machine
  li    t0, 0x4321
  add   t0, t0, s6
  bne   t1, t0, fail
  addi  gp, gp, 2
  .endm
  sizes 0
  sizes 1
  # 5: the line is in the cache through its physical address; clean and flush through the page that is not cached
  li    a6, PA + 0x200
  li    a4, VA + 0x200
  add   a5, s6, a6
  sd    a5, 0(a6)
  smode
  cbo.clean (a4)
  ld    t1, 0(a4)
  machine
  bne   t1, a5, fail
  addi  a5, a5, 77
  sd    a5, 8(a6)
  smode
  cbo.flush (a4)
  ld    t1, 8(a4)
  addi  t1, t1, 1
  sd    t1, 8(a4)
  machine
  ld    t1, 8(a6)
  addi  a5, a5, 1
  bne   t1, a5, fail
  cbo.flush (a6)
  addi  gp, gp, 2
  # 6: large pages: 64 KiB in page 16 on, 2 MiB at VA + 4 MiB
  li    a6, PA + 0x1a100
  cbo.flush (a6)
  li    a7, 0x80612340
  cbo.flush (a7)
  li    a4, VA + 0x1a100
  li    a5, VA + 0x412340
  smode
  sd    s6, 0(a4)
  sd    a4, 0(a5)
  ld    t1, 0(a4)
  bne   t1, s6, fail
  ld    t2, 0(a5)
  bne   t2, a4, fail
  machine
  copy  PA + 0x1a100, PA + 0x3040
  li    t0, PA + 0x3040
  ld    t1, 0(t0)
  bne   t1, s6, fail
  cbo.flush (t0)
  addi  gp, gp, 2
  # 7: stores and loads of both kinds mixed: a load that is not cached waits for the store before it
  li    a4, VA + 0x400
  li    a5, VA + 0x3400
  smode
  li    t2, 20
1:
  sd    t2, 0(a4)
  sd    t2, 0(a5)
  ld    t3, 0(a4)
  ld    t4, 0(a5)
  bne   t3, t2, fail
  bne   t4, t2, fail
  sb    t3, 3(a4)
  lw    t3, 0(a4)
  sd    t3, 8(a5)
  addi  t2, t2, -1
  bnez  t2, 1b
  machine
  addi  gp, gp, 2
  addi  s6, s6, -1
  bnez  s6, again

  # 8: 48 other pages push page 0 out of the TLB for loads and stores (32 entries).  The next load must not find it as a normal
  # page in the second-level TLB: then the line would be in the cache, and the program would not see what the device writes later
  li    t0, ((PA >> 2) + (64 << 10)) | 0xcf
  addi  t1, s8, 64 * 8
  li    t2, 48
1:
  sd    t0, 0(t1)
  addi  t0, t0, 1 << 10
  addi  t1, t1, 8
  addi  t2, t2, -1
  bnez  t2, 1b
  sfence.vma
  li    a4, VA + 0x700
  li    a6, PA + 0x3000
  .irp  val, 0x51, 0x52
  li    t0, \val
  sd    t0, 8(a6)
  cbo.flush (a6)
  copy  PA + 0x3000, PA + 0x700
  smode
  ld    t1, 8(a4)
  li    t0, \val
  bne   t1, t0, fail
  li    t1, VA + (64 << 12)
  li    t2, 48
  li    t3, 0x1000
1:
  ld    t4, 0(t1)
  add   t1, t1, t3
  addi  t2, t2, -1
  bnez  t2, 1b
  ld    t1, 8(a4)
  bne   t1, t0, fail
  machine
  .endr
  addi  gp, gp, 2

  # 9: cbo.zero in both kinds of page: the next load, the next store and a device find the zeros in the memory at once, and
  # nothing stays in the cache: a load of the cached address sees what the device writes.  First with nothing in the cache,
  # then with a changed line there; the lines beside it stay
  .macro clear n, dirty
  li    a4, VA + (\n << 12) + 0x540
  li    a6, PA + (\n << 12) + 0x540
  li    a7, PA + 0x3000
  li    t0, 0x123
  .irp  o, -8, 0, 24, 56, 64
  smode
  sd    t0, \o(a4)
  machine
  .endr
  .if   \dirty
  sd    t0, 16(a6)
  .endif
  smode
  cbo.zero 0(a4)
  ld    t1, 0(a4)
  ld    t2, 56(a4)
  or    t1, t1, t2
  ld    t2, 16(a4)
  or    t1, t1, t2
  sd    a4, 24(a4)
  addi  a5, a4, 37                     # any address of the line
  .rept 3
  cbo.zero 0(a5)
  .endr
  sd    a4, 8(a4)
  ld    t2, 24(a4)
  or    t1, t1, t2
  ld    t3, 8(a4)
  ld    t4, -8(a4)
  ld    s5, 64(a4)
  machine
  bnez  t1, fail
  bne   t3, a4, fail
  li    t0, 0x123
  bne   t4, t0, fail
  bne   s5, t0, fail
  sd    x0, 8(a7)                      # behind the cache: the memory has what the loads have seen
  cbo.flush (a7)
  copy  PA + (\n << 12) + 0x540, PA + 0x3000
  ld    t1, 8(a7)
  bne   t1, a4, fail
  ld    t1, 56(a7)
  bnez  t1, fail
  sd    a7, 0(a7)
  cbo.flush (a7)
  copy  PA + 0x3000, PA + (\n << 12) + 0x540
  ld    t1, 0(a6)
  bne   t1, a7, fail
  cbo.flush (a6)
  addi  gp, gp, 2
  .endm
  clear 0, 0
  clear 1, 0
  clear 0, 1
  clear 1, 1

#ifdef OWN
  li    a4, VA + 0x500
  li    t2, 5
  try   7, VA + 0x500, amoadd.d x5, t2, (a4)
  try   5, VA + 0x500, lr.w x5, (a4)
  try   7, VA + 0x500, sc.d x5, t2, (a4)
  li    a4, VA + 0x1500
  try   7, VA + 0x1500, amoswap.w x5, t2, (a4)
  # an invalidate through such a page drops the line of the cache
  li    a6, PA + 0x600
  li    a4, VA + 0x600
  li    t2, 0x12
  sd    t2, 0(a6)
  cbo.clean (a6)
  sd    x0, 0(a6)
  smode
  cbo.inval (a4)
  ld    t1, 0(a4)
  machine
  bne   t1, t2, fail
  ld    t1, 0(a6)
  bne   t1, t2, fail
#endif

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 4
trap:
  csrr  t5, mcause
  li    t6, 9
  bne   t5, s1, fail
  beq   s1, t6, 2f
  csrr  t5, mtval
  bne   t5, s2, fail
  li    s3, 1
2:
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
  .balign 4096
root:   .fill 512, 8, 0
level1: .fill 512, 8, 0
level0: .fill 512, 8, 0
