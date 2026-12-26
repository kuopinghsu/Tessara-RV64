# A bus error that goes away: the simulator answers only the first reads of the line at 0x80100000 with an error (--errline
# 0x80100000 --errn 5).  The trap handler returns to the same instruction, which has to ask the bus again: a cache must not keep
# the failed line.  First for instructions, then for a load of the same line.  Without --cosim: Spike knows no bus errors.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
_start:
  la    t0, trap
  csrw  mtvec, t0
  li    s0, 0                           # traps
  li    s1, 1                           # expected cause
  la    a1, bad
  jalr  ra, 0(a1)
  li    t1, 0x1234
  bne   a0, t1, fail
  beqz  s0, fail                        # no error at all: the options are missing
  ld    a2, 16(a1)
  li    t1, 0x55aa
  bne   a2, t1, fail
  li    a0, 1
  j     exit
fail:
  slli  a0, s0, 1
  ori   a0, a0, 0x101
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .p2align 2
trap:                                   # the same instruction again, at most 20 times
  addi  s0, s0, 1
  csrr  t0, mcause
  bne   t0, s1, fail
  li    t0, 20
  bgtu  s0, t0, fail
  mret

  .p2align 20
bad:
  li    a0, 0x1234
  ret
  .p2align 3
  .dword 0x55aa
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
