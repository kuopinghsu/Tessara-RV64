# Branch prediction: what the direction tables have to learn.  Event 4 counts the branches that were predicted wrong; each part
# runs until the tables know it, and then the rest of the run has to stay below a limit.
#   1  three taken branches in one block of 16 bytes: the BTB has two ways, so one of them is always missing in it
#   2  the end of a loop that only the branches before the loop tell: the history has to reach over all rounds of it
#   3  a series of branches that comes again and again, after other code has filled the tables with entries that were useful for it
#   4  two branches in each group of four instructions: with 4 issues a round of the loop takes one cycle, so the checkpoints have
#      to be given free as fast as they are taken, although the tables learn from one branch in a cycle
#   5  a branch that is taken for the first time after 100 rounds, in a loop that fits into one fetch: its entry has to get into the
#      BTB although the row is read in every cycle.  Without it, every round has a redirect before the renaming (event 40)
  .option norelax
  .globl _start
  .equ  N3, 768                        # branches in the series of part 3
  .section .text.init, "ax"

  .macro start ev                      # t0 is used
  li    t0, \ev
  csrw  mhpmevent3, t0
  csrw  mhpmcounter3, x0
  .endm
  .macro below n                       # the count since start
  csrr  s3, mhpmcounter3
  li    t0, \n
  bgeu  s3, t0, fail
  .endm
  .macro walk                          # one branch for each of the N3 bytes at a0, a1 times
1:
  mv    t0, a0
  li    t1, N3
2:
  lbu   t2, 0(t0)
  addi  t0, t0, 1
  addi  t1, t1, -1
  beqz  t2, 3f
  addi  a2, a2, 1
3:
  bnez  t1, 2b
  addi  a1, a1, -1
  bnez  a1, 1b
  ret
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  csrw  mcountinhibit, x0
  csrw  mhpmevent4, x0

  # the issue width: slots of dispatch in a cycle
  start 16
  li    t0, 1
  csrw  mhpmevent4, t0
  csrw  mhpmcounter4, x0
  .rept 200
  addi  t1, t1, 1
  .endr
  csrr  s2, mhpmcounter3
  csrr  t1, mhpmcounter4
  add   s2, s2, t1                     # the two counts are not of the same cycle: round to the next number
  srli  t2, t1, 1
  sub   s2, s2, t2
  divu  s2, s2, t1

  # 1: the target of the third branch is known too late for the fetch, but the direction is not wrong
  li    s1, 1
  li    a0, 0
  li    a1, 50
  call  three
  start 4
  li    a1, 200
  call  three
  below 40

  # 2: 24 rounds, or 40 with 4 issues, whose history is twice as long
  li    s1, 2
  li    a2, 24
  li    t0, 4
  bne   s2, t0, 1f
  li    a2, 40
1:
  li    a1, 300
  call  loops
  start 4
  li    a1, 100
  call  loops
  below 30

  # 3
  li    s1, 3
  la    a0, bits
  li    t0, 2 * N3
  li    t1, 0x1d872b41                 # xorshift
  add   t2, a0, t0
  mv    t3, a0
1:
  slliw t4, t1, 13
  xor   t1, t1, t4
  srliw t4, t1, 17
  xor   t1, t1, t4
  slliw t4, t1, 5
  xor   t1, t1, t4
  srliw t4, t1, 31
  sb    t4, 0(t3)
  addi  t3, t3, 1
  bne   t3, t2, 1b
  li    a1, 24
  call  walk1
  la    a0, bits + N3
  li    a1, 12
  call  walk2
  start 4
  la    a0, bits + N3
  li    a1, 8
  call  walk2
  below 500

  # 4: without rounds of the first part, in which the tables still learn
  li    s1, 4
  li    t0, 4
  bne   s2, t0, 1f
  li    a0, 1
  li    a1, 500
  call  two
  csrr  s4, mcycle
  li    a1, 4000
  call  two
  csrr  s3, mcycle
  sub   s3, s3, s4
  li    t0, 5000
  bgeu  s3, t0, fail
1:

  # 5: the first bytes are not zero, so the branch is not taken there
  li    s1, 5
  la    a0, bits
  li    t0, 100
  li    t1, 1
1:
  sb    t1, 0(a0)
  addi  a0, a0, 1
  addi  t0, t0, -1
  bnez  t0, 1b
  li    t0, 2 * N3 - 100
1:
  sb    x0, 0(a0)
  addi  a0, a0, 1
  addi  t0, t0, -1
  bnez  t0, 1b
  la    a0, bits
  li    a1, 2 * N3
  li    a2, 0
  start 40
  call  count
  below 60
  li    t0, 100
  bne   a2, t0, fail
  li    a0, 1
  j     out
trap:
  csrr  s3, mcause
fail:                                  # number of the part, wrong predictions
  slli  a0, s1, 1
  ori   a0, a0, 1
out:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .balign 64
three:
  addi  a1, a1, -1
  j     1f
  .balign 16
1:
  c.beqz a0, 11f
2:
  c.beqz a0, 12f
3:
  c.beqz a0, 13f
  .balign 16
11:
  j     2b
  .balign 16
12:
  j     3b
  .balign 16
13:
  bnez  a1, three
  ret

  .balign 64
loops:
  mv    t0, a2
1:
  addi  t0, t0, -1
  bnez  t0, 1b
  addi  a1, a1, -1
  bnez  a1, loops
  ret

  .balign 64
two:
  addi  a2, a2, 1
  beqz  a0, two
  addi  a1, a1, -1
  bnez  a1, two
  ret

  .balign 64
count:                                 # 14 bytes
  lbu   a3, 0(a0)
  addi  a0, a0, 1
  c.beqz a3, 1f
  addi  a2, a2, 1
1:
  addi  a1, a1, -1
  bnez  a1, count
  nop
  ret

  .balign 64
walk1:
  walk
  .balign 4096
  .zero 100
walk2:
  walk

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost:
  .dword 0
  .globl fromhost
fromhost:
  .dword 0
  .bss
  .balign 64
bits:
  .zero 2 * N3
