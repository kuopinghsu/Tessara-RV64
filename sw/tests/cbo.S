# Cache-block operations (Zicbom) seen from the memory: the DMA device of the testbench copies lines behind the cache.  Checks
# that a clean writes back, that an invalidate drops the stores to the line and nothing else, when an invalidate has to be a
# flush, and which accesses fault.  Without --cosim: Spike has no cache, so it does not lose the stores of a dropped line.
  .option norelax
  .option arch, +zicbom
  .globl _start
  .section .text.init, "ax"
  .equ DMA, 0x10001000
  .equ SRC, 0x80200000                       # each test has lines of its own
  .equ DST, 0x80310000                       # other low tag bits than SRC: only then the cache can keep a line of both
  .equ FAR, 0x90000000                       # behind the memory of 256 MB

  .macro fill reg, val                       # the line at \reg, as stores of 8 bytes
  li    t0, \val
  .irp  o, 0, 8, 16, 24, 32, 40, 48, 56
  sd    t0, \o(\reg)
  .endr
  .endm
  .macro same reg, val                       # all 8 words of the line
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
  .macro next                                # new lines, next number
  addi  a0, a0, 256
  addi  a1, a1, 256
  addi  gp, gp, 2
  .endm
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
  .macro user mode, menv, senv               # 0 U, 1 S; goes on behind the macro
  csrw  menvcfg, \menv
  csrw  senvcfg, \senv
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, \mode << 11
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  .endm
  .macro machine                             # back to machine mode
  li    s1, 8
  la    s4, 1f
  ecall
1:
  .endm

_start:
  li    gp, 3                                # number of the test, for the exit code
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    s0, DMA
  li    a0, SRC
  li    a1, DST
  li    s6, 3                                # everything three times: the branch predictor knows the way by then
again:
  # 1: without a clean the memory has the old line, so the tests below see something
  fill  a0, 0x11
  cbo.clean (a0)
  fill  a0, 0x22
  copy  a0, a1
  cbo.inval (a1)
  same  a1, 0x11
  same  a0, 0x22
  next
  # 2: clean writes back and keeps the line
  fill  a0, 0x33
  cbo.clean (a0)
  copy  a0, a1
  cbo.inval (a1)
  same  a1, 0x33
  fill  a1, 0x44
  cbo.clean (a1)
  copy  a1, a0
  same  a0, 0x33                             # still in the cache
  cbo.inval (a0)
  same  a0, 0x44
  next
  # 3: flush writes back and drops the line
  fill  a0, 0x55
  fill  a1, 0x66
  cbo.flush (a0)
  cbo.flush (a1)
  copy  a0, a1
  same  a1, 0x55
  same  a0, 0x55
  cbo.flush (a1)                             # of a clean line
  copy  a1, a0
  same  a1, 0x55
  next
  # 4: invalidate drops stores, also those still in the write buffer, and does not touch the lines beside it
  addi  a2, a0, 64
  addi  a3, a0, 128
  fill  a0, 0x77
  fill  a2, 0x77
  fill  a3, 0x77
  cbo.clean (a0)
  cbo.clean (a2)
  cbo.clean (a3)
  fill  a0, 0x88
  fill  a3, 0x88
  fill  a2, 0x88
  cbo.inval 0(a2)
  same  a2, 0x77
  same  a0, 0x88
  same  a3, 0x88
  next
  # 5: any address in the line, a line that is not in the cache, one in a full set
  addi  a2, a0, 63
  fill  a0, 0x99
  cbo.clean (a2)
  fill  a0, 0xaa
  addi  a2, a0, 13
  cbo.inval (a2)
  cbo.inval (a2)
  cbo.clean (a2)
  cbo.flush (a2)
  same  a0, 0x99
  li    t2, 4096
  .rept 6
  add   a2, a2, t2
  sb    x0, 0(a2)
  .endr
  cbo.clean (a0)
  same  a0, 0x99
  next
  # 6: the invalidate of lower modes: menvcfg and senvcfg decide between invalidate and flush
  .macro inv mode, menv, senv, want
  li    a2, \menv
  li    a3, \senv
  fill  a0, 0xbb
  cbo.clean (a0)
  user  \mode, a2, a3
  fill  a0, 0xcc
  cbo.inval (a0)
  machine
  cbo.inval (a0)
  same  a0, \want
  next
  .endm
  inv   1, 0x30, 0x00, 0xbb
  inv   1, 0x10, 0x30, 0xcc
  inv   0, 0x30, 0x30, 0xbb
  inv   0, 0x10, 0x30, 0xcc
  inv   0, 0x30, 0x10, 0xcc
  inv   0, 0x10, 0x10, 0xcc
  # 7: a store and an invalidate behind a page fault or a wrong branch do nothing
  fill  a0, 0xdd
  div   t2, a0, s6
  and   t2, t2, x0
  beqz  t2, 1f
  cbo.inval (a0)
1:
  same  a0, 0xdd
  next
  # 8: outside of the memory: devices have no cache lines, addresses without anything fault
  li    a2, 0x10000007
  cbo.clean (a2)
  cbo.flush (a2)
  cbo.inval (a2)
  li    a2, FAR + 5
  try   7, FAR + 5, cbo.clean 0(a2)
  try   7, FAR + 5, cbo.flush 0(a2)
  try   7, FAR + 5, cbo.inval 0(a2)
  li    a2, 0x123456789abcdef0
  try   7, 0x123456789abcdef0, cbo.inval 0(a2)
  # 9: a load right behind it has the new line, with the prefetcher at work
  li    s7, 16
  addi  a2, a0, 1024
  addi  a3, a1, 1024
1:
  fill  a2, 0xee
  cbo.flush (a2)
  ld    t0, 0(a3)
  copy  a2, a3
  cbo.inval (a3)
  ld    t2, 0(a3)
  li    t0, 0xee
  bne   t2, t0, fail
  addi  a2, a2, 64
  addi  a3, a3, 64
  addi  s7, s7, -1
  bnez  s7, 1b
  addi  gp, gp, 2
  addi  a0, a0, 2047
  addi  a0, a0, 1
  addi  a1, a1, 2047
  addi  a1, a1, 1
  addi  s6, s6, -1
  bnez  s6, again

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
