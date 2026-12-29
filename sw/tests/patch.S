# Ziccif: an aligned instruction of 32 bits is fetched in one piece.  The program changes four of them with sw and calls them without fence.i.
# So it may get the old or the new ones, but never one half of each.  Often the line is on its way to the memory while the I-cache
# reads it from there.  Behind a fence.i only the new ones are right (Zifencei).
# The line must not be fetched on a wrong path before the time has come, or the I-cache always has the old ones.  So every call goes
# through one jump (go).  When it goes to the line, its last target was another one, and the address depends on the end of the loop that waits.
# Not compared with Spike: what a fetch gets without fence.i depends on the caches.
  .option norelax
  .option norvc
  .option arch, +zicbom
  .globl _start
  .section .text.init, "ax"
  .equ  ROUNDS, 192
  .equ  WAYS, 12                       # more lines than a set of the I-cache has
  .equ  FAR, 0x80400000                # memory that is not in the D-cache
  .equ  OLD, 0x12345                   # the two values differ in both halves of the instruction, and a mixture would be a third one
  .equ  NEW, 0xedcba

_start:
  li    gp, 3
  la    t0, fail
  csrw  mtvec, t0
  la    s0, f
  la    s1, area
  li    s2, 4096
  # lines of the same set, with a ret in each
  li    t0, WAYS
  mv    t1, s1
  li    t2, 0x00008067
1:
  sw    t2, 0(t1)
  add   t1, t1, s2
  addi  t0, t0, -1
  bnez  t0, 1b
  fence.i
  la    s3, words                      # the four instructions with one value, then with the other
  li    s4, ROUNDS
  li    s5, 0                          # instructions that were the old ones
  li    s6, 0                          # ... the new ones
  li    s7, OLD << 12                  # the value before this round, as lui writes it
  li    s8, NEW << 12
  li    s11, FAR
  sext.w s7, s7
  sext.w s8, s8

round:
  la    t1, other
  jal   go
  # the I-cache loses the line
  li    s9, WAYS
  mv    s10, s1
1:
  jalr  ra, 0(s10)
  add   s10, s10, s2
  addi  s9, s9, -1
  bnez  s9, 1b
  # other instructions: at the start of the line, at the end of 16 bytes twice, and at the end of the line
  andi  t0, s4, 1
  slli  t0, t0, 4
  add   t0, t0, s3
  lw    t1, 0(t0)
  lw    t2, 4(t0)
  lw    t3, 8(t0)
  lw    t4, 12(t0)
  sw    t1, 0(s0)
  sw    t2, 12(s0)
  sw    t3, 28(s0)
  sw    t4, 60(s0)
  # in every other pair of rounds the line goes to the memory, and the fetch starts 0 to 39 cycles later, or in some rounds so late that
  # it must find the new ones.  cbo.clean has to wait for a store that misses the cache, so the fetch can be the first one
  andi  t0, s4, 2
  beqz  t0, 2f
  sd    x0, 0(s11)
  li    t0, 4096 + 64
  add   s11, s11, t0
  cbo.clean (s0)
2:
  srli  t0, s4, 2
  addi  t0, t0, 1
  li    t1, 41
  blt   t0, t1, 1f
  li    t0, 1000
1:
  addi  t0, t0, -1
  bnez  t0, 1b
  slli  t1, t0, 6                      # on a wrong path the loop is not at its end, and this leads to another line
  add   t1, t1, s0
  jal   go
  .irp  r, a0, a1, a2, a3
  beq   \r, s8, 1f
  bne   \r, s7, fail                   # neither the old nor the new instruction
  addi  s5, s5, 1
  j     2f
1:
  addi  s6, s6, 1
2:
  .endr
  # behind the fence all four are new
  fence.i
  mv    t1, s0
  jal   go
  .irp  r, a0, a1, a2, a3
  bne   \r, s8, fail2
  .endr
  mv    t0, s7
  mv    s7, s8
  mv    s8, t0
  addi  s4, s4, -1
  bnez  s4, round
  # both kinds were there, otherwise the program has tested nothing
  addi  gp, gp, 4
  beqz  s5, fail
  beqz  s6, fail
  li    gp, 1
  j     fail
fail2:
  addi  gp, gp, 2
  .balign 4
fail:
  la    t0, tohost
1:
  sd    gp, 0(t0)
  j     1b

  .balign 64
go:
  jr    t1
  .balign 64
other:
  ret

  .balign 64
words:                                 # the first round has an even number: it puts the new ones in
  .irp  v, NEW, OLD
  lui   a0, \v
  lui   a1, \v
  lui   a2, \v
  lui   a3, \v
  .endr

  .balign 4096
  .space 1024
f:
  lui   a0, OLD
  nop
  nop
  lui   a1, OLD
  nop
  nop
  nop
  lui   a2, OLD
  .rept 7
  nop
  .endr
  lui   a3, OLD
  ret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
  .space 1024                          # the set of f
area:
  .space 4096 * WAYS
