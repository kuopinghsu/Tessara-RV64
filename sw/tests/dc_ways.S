# The ways of the D-cache.  Every set has to hold as many lines as the cache has ways, whichever port loads them, and when one more comes, the line that was
# used first has to go.  Nothing of this changes a value, so it is counted: event 6, lines requested by the data cache.  The program finds the number of
# ways in one set, 4, 8 or 16, and expects it in all the others; with WAYS it has to be this one.  It goes from the last set to the first one, because the
# prefetcher follows rising addresses only.  A load can run ahead of an instruction that reads or clears the counter.  So the address of every load that
# follows needs the value that this instruction has read (t2, always 0 after the "and").
  .option norelax
  .option norvc
  .globl _start
  .text
#define LINES 32
  .equ  AREA, 0x80200000                # 32 pages, each has one line of every set
.macro lines serial                     # loads from the first s2 lines of the set, one after the other or as many at once as the ports take
  mv    a1, s2
  li    t1, 0
1:
  max   a3, a1, s9                      # behind the last line comes a wrong path: only this line again, and no other one
  sub   a3, s2, a3
  slli  a3, a3, 12
  add   a3, a3, t2
  .if \serial
  add   a3, a3, t1
  .endif
  ld    t1, 8(a3)
  .if \serial
  and   t1, t1, x0
  .endif
  addi  a1, a1, -1
  bnez  a1, 1b
.endm
_start:
  li    gp, 3
  la    t0, fail
  csrw  mtvec, t0
  li    t0, 6
  csrw  mhpmevent3, t0
  csrw  mcountinhibit, x0
  li    s0, AREA + 63 * 64              # first line of the set
  li    s1, 0                           # ways, 0: not known yet
  li    s9, 1
  li    s10, 4096
next_set:
  mv    a0, s0                          # none of these lines is in the cache
  li    a1, LINES
1:
  .insn i 0x0f, 2, x0, a0, 2            # cbo.flush
  add   a0, a0, s10
  addi  a1, a1, -1
  bnez  a1, 1b
  bnez  s1, known
  li    s2, 4                           # how many lines stay?
try:
  jal   use
  jal   count
  bnez  a7, tried
  mv    s1, s2
  slli  s2, s2, 1
  li    t0, LINES
  bne   s2, t0, try
tried:
  li    gp, 5
  li    t0, 4                           # not even 4 stay
  bltu  s1, t0, fail
#ifdef WAYS
  li    gp, 7
  li    t0, WAYS
  bne   s1, t0, fail
#endif
  j     next_set                        # this set again, as the others
known:
  li    gp, 9
  mv    s2, s1
  jal   use
  jal   count
  bnez  a7, fail
  li    gp, 11
  addi  s2, s1, 1                       # the same ones in their order, and one more
  jal   use
  add   s0, s0, s10                     # all but the first one are there
  mv    s2, s1
  jal   count
  bnez  a7, fail
  li    gp, 13
  sub   s0, s0, s10
  li    s2, 1                           # and this one is not
  jal   count
  bne   a7, s9, fail
  addi  s0, s0, -64
  li    t0, AREA
  bgeu  s0, t0, next_set
  li    gp, 1
fail:
  la    t0, tohost
  sd    gp, 0(t0)
1:
  j     1b

use:
  and   t2, a7, x0                      # not before the last value has been read
  add   t2, t2, s0
  lines 1
  fence
  ret

count:                                  # a7: lines requested by two passes over s2 lines
  fence
  csrrw t2, mhpmcounter3, x0
  and   t2, t2, x0
  add   t2, t2, s0
  lines 0
  lines 0
  fence
  .rept 16                              # events are counted some cycles later
  addi  a2, a2, 0
  .endr
  csrr  a7, mhpmcounter3
  ret

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
