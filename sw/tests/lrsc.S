# Reservations: when sc has to fail, that memory then stays as it was, and that a loop of lr and sc comes to an end whatever the interrupts
# in between do: they have a loop of their own, whose sc takes the reservation, and write back, drop or replace the line.  The loops
# keep to the rules for which the architecture promises success (RsrvEventual in the profile).
# Lockstep takes the failures of sc from the core, so the program counts them.  With -DOWN also an sc to other bytes of the reservation:
# it works in the core, which keeps 8 bytes, and not in Spike, which wants the address of the lr.
  .option norelax
  .option norvc
  .option arch, +zicbom, +zicboz
  .globl _start
  .section .text.init, "ax"
  .equ  CMP, 0x02004000                # mtimecmp
  .equ  MTIME, 0x0200bff8
  .equ  DMA, 0x10001000
  .equ  LOOPS, 400                     # operations of each kind

  .macro next
  addi  gp, gp, 2
  .endm
  .macro same at, val
  ld    t5, \at
  li    t6, \val
  bne   t5, t6, fail
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  la    a0, area
  li    a1, 4096
  add   a1, a1, a0                     # another page, the same set of the cache
  li    s9, 0                          # interrupts
  sc.d  t0, x0, (a0)                   # leaves none behind
  # 1: without a reservation it fails, with one it works, and only once
  li    t1, 5
  sd    t1, 0(a0)
  li    t1, 6
  sc.d  t0, t1, (a0)
  beqz  t0, fail
  same  0(a0), 5
  lr.d  t0, (a0)
  sc.d  t2, t1, (a0)
  bnez  t2, fail
  sc.d  t2, x0, (a0)
  beqz  t2, fail
  same  0(a0), 6
  next
  # 2: a second lr counts, not the first one
  lr.d  t0, (a0)
  lr.d  t0, 0(a1)
  sc.d  t2, x0, (a0)
  beqz  t2, fail
  same  0(a0), 6
  sc.d  t2, x0, (a1)                   # the one before has taken the reservation, although it has failed
  beqz  t2, fail
  next
  # 3: an address outside of the 64 bytes that a reservation may have: the next line, the line before, the same set, another page
  .irp  d, 64, -64, 128, -2048
  lr.d  t0, (a0)
  addi  a2, a0, \d
  sd    x0, 0(a2)
  li    t1, 7
  sc.d  t2, t1, (a2)
  beqz  t2, fail
  same  0(a2), 0
  .endr
  lr.w  t0, (a0)
  sd    x0, 0(a1)
  li    t1, 7
  sc.w  t2, t1, (a1)
  beqz  t2, fail
  same  0(a1), 0
  next
  # 4: other sizes and places in the 8 bytes: both answers are allowed, but the memory has to agree with the answer
#ifdef OWN
  .macro mix  l, s, d
  li    t1, 0x1111111122222222
  sd    t1, 0(a0)
  li    t1, 0x3333333344444444
  \l    t0, (a0)
  addi  a2, a0, \d
  \s    t2, t1, (a2)
  ld    t3, 0(a0)
  li    t4, 0x1111111122222222
  bnez  t2, 1f
  li    t4, 0x3333333344444444
  .ifc  \s, sc.w
  .if   \d
  li    t4, 0x4444444422222222
  .else
  li    t4, 0x1111111144444444
  .endif
  .endif
1:
  bne   t3, t4, fail
  .endm
  mix   lr.d, sc.w, 0
  mix   lr.d, sc.w, 4
  mix   lr.w, sc.d, 0
  mix   lr.w, sc.w, 4
  mix   lr.w, sc.w, 0
  bnez  t2, fail                       # this one is a pair
#endif
  next
  # 5: results: lr.w and sc.w extend the sign, sc gives 0 or 1, and nothing happens in x0
  li    t1, 0x80000001
  sd    x0, 0(a0)
  lr.w  t0, (a0)
  sc.w  t2, t1, (a0)
  bnez  t2, fail
  lr.w.aq t0, (a0)
  sext.w t1, t1
  bne   t0, t1, fail
  sc.w.rl x0, x0, (a0)
  same  0(a0), 0
  sc.w  t2, t1, (a0)
  addi  t2, t2, -1
  bnez  t2, fail
  next
  # 6: a device writes the bytes, and the program has seen it: sc fails.  The cache does not know of the device, so cbo.inval comes before
  # the load, or cbo.flush, as the line is not dirty.  One lr of all 8 bytes, one of the 4 bytes at the end
  .macro dma  l, s, d, op
  li    t1, 0x1111111122222222
  sd    t1, 0(a0)
  li    t1, 0x3333333344444444
  sd    t1, 0(a1)
  cbo.clean (a0)
  cbo.clean (a1)
  li    s0, DMA
  li    t1, 64
  addi  a2, a0, \d
  sd    a1, 0(s0)
  sd    a0, 8(s0)
  fence
  \l    t0, (a2)
  sd    t1, 16(s0)                     # copies the line at a1 to a0
  fence
  \op   (a0)
  same  0(a0), 0x3333333344444444
  \s    t2, x0, (a2)
  beqz  t2, fail
  same  0(a0), 0x3333333344444444
  .endm
  dma   lr.d, sc.d, 0, cbo.inval
  dma   lr.w, sc.w, 4, cbo.inval
  dma   lr.d, sc.d, 0, cbo.flush
  dma   lr.w, sc.w, 4, cbo.flush
  next
  # ... the same without a cache-block operation: the line has to leave the cache, because 40 others of its set come in.  A single
  # one of them does not take the reservation away
  .macro gone l, s, d
  li    t1, 0x1111111122222222
  sd    t1, 0(a0)
  li    t1, 0x3333333344444444
  sd    t1, 0(a1)
  cbo.clean (a0)
  cbo.clean (a1)
  li    s0, DMA
  li    t1, 64
  addi  a2, a0, \d
  sd    a1, 0(s0)
  sd    a0, 8(s0)
  slli  t3, a0, 52
  srli  t3, t3, 52
  li    t4, 0x80400000
  add   t3, t3, t4                     # the same set
  li    t4, 4096
  fence
  \l    t0, (a2)
  lb    x0, 0(t3)
  fence
  \s    t2, t0, (a2)
  bnez  t2, fail
  cbo.clean (a0)
  li    t5, 40
  fence
  \l    t0, (a2)
  sd    t1, 16(s0)                     # copies the line at a1 to a0
  fence
1:
  add   t3, t3, t4
  lb    x0, 0(t3)
  addi  t5, t5, -1
  bnez  t5, 1b
  fence
  same  0(a0), 0x3333333344444444
  \s    t2, x0, (a2)
  beqz  t2, fail
  same  0(a0), 0x3333333344444444
  .endm
  gone  lr.d, sc.d, 0
  gone  lr.w, sc.w, 4
  # every cache-block operation takes the reservation away, on its line and on another one
  .macro ends op, at, val
  li    t1, 0x1234
  sd    t1, 0(a0)
  cbo.clean (a0)
  cbo.clean (a1)
  lr.d  t0, (a0)
  \op   (\at)
  sc.d  t2, x0, (a0)
  beqz  t2, fail
  same  0(a0), \val
  .endm
  .irp  r, a0, a1
  ends  cbo.inval, \r, 0x1234
  ends  cbo.clean, \r, 0x1234
  ends  cbo.flush, \r, 0x1234
  .endr
  ends  cbo.zero, a0, 0
  ends  cbo.zero, a1, 0x1234
  next
  # 7: loops with an interrupt every 100 to 300 cycles; the handler does something else to the line each time
  sd    x0, 0(a0)
  sd    x0, 8(a0)
  sd    x0, 0(a1)
  la    s11, other
  sd    x0, 0(s11)
  li    a3, CMP
  li    a4, MTIME
  ld    t0, 0(a4)
  addi  t0, t0, 1
  sd    t0, 0(a3)
  li    t0, 0x80
  csrw  mie, t0
  csrsi mstatus, 8
  li    s2, LOOPS
  li    s3, 0                          # failures
  .macro loop l, s, at, moves, op:vararg  # one operation of the kind t0 = t0 op ...
  mv    s6, s9
  li    s5, -1
1:
  addi  s5, s5, 1                      # tries that have failed
  \l    t0, (\at)
  \op
  .rept \moves
  mv    t1, t0
  .endr
  \s    t2, t0, (\at)
  bnez  t2, 1b
  add   s3, s3, s5
  sub   s6, s9, s6                     # each of them needs an interrupt of its own: nothing else takes the reservation away
  bltu  s6, s5, fail
  .endm
4:
  loop  lr.d, sc.d, a0, 0, addi t0, t0, 1
  addi  a5, a0, 8
  loop  lr.w.aq, sc.w.rl, a5, 0, addiw t0, t0, 3
  loop  lr.d.aqrl, sc.d.aqrl, a1, 0, add t0, t0, s2
  .rept 4                              # as long as allowed: 16 instructions from the counter to the branch
  loop  lr.d, sc.d, a0, 11, addi t0, t0, 1
  .endr
  addi  s2, s2, -1
  bnez  s2, 4b
  csrci mstatus, 8
  same  0(a0), 5 * LOOPS
  same  8(a0), 3 * LOOPS
  same  0(a1), LOOPS * (LOOPS + 1) / 2
  ld    t0, 0(s11)
  bne   t0, s9, fail                   # the loops of the handler have counted all of its calls
  li    t1, 20                         # there were interrupts, and some of them met a loop
  bltu  s9, t1, fail
  beqz  s3, fail
  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 4
trap:
  csrr  t3, mcause
  li    t4, (1 << 63) | 7
  bne   t3, t4, fail
  addi  s9, s9, 1
1:
  lr.d  t3, (s11)
  addi  t3, t3, 1
  sc.d  t4, t3, (s11)
  bnez  t4, 1b
  andi  t3, s9, 3
  beqz  t3, 2f
  addi  t3, t3, -1
  beqz  t3, 3f
  addi  t3, t3, -1
  beqz  t3, 4f
  j     5f
2:
  cbo.flush (a0)                       # drops the line, its data are in the memory
  cbo.flush (a1)
  j     5f
3:
  cbo.clean (a0)
  j     5f
4:                                     # lines of the same set replace it, more than the largest cache has ways
  li    t4, 4096
  add   t3, a1, t4
  .rept 18
  lb    x0, 0(t3)
  add   t3, t3, t4
  .endr
5:
  ld    t3, 0(a4)
  andi  t4, s9, 1
  add   t3, t3, t4
  addi  t3, t3, 1
  sd    t3, 0(a3)
6:                                     # until the device has it
  csrr  t3, mip
  andi  t3, t3, 0x80
  beqz  t3, 7f
  csrr  t4, time
  ld    t3, 0(a3)
  bltu  t4, t3, 6b
7:
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
  .space 1024
area:
  .space 4096 * 22
other:
  .space 64
