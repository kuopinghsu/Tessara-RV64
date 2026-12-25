# A stale BTB entry ends a fetch block in the middle of a 32-bit instruction and
# its predicted target cannot be fetched.  The fault belongs to the wrong path
# and must not be reported for the instruction itself.
# (Found by booting Linux in lockstep: instruction access fault on a good PC.)
  .option norelax
  .globl _start
  .text
_start:
  la    t0, trap
  csrw  mtvec, t0
  li    s0, 0                 # number of traps taken
  li    s1, 0                 # number of traps expected
  li    s2, 40                # rounds
round:
  # ---- slot: "c.jr a5" to an address that cannot be fetched, a5 = 0x100
  la    t1, slot
  li    t2, 0x8782            # c.jr a5
  sh    t2, 0(t1)
  li    t2, 0x0001            # c.nop
  sh    t2, 2(t1)
  fence.i
  li    s3, 6                 # train the predictor
1: li   a5, 0x100
  la    s4, 2f                # where the handler continues
  addi  s1, s1, 1
  jal   ra, enter
2: addi s3, s3, -1
  bnez  s3, 1b
  bne   s0, s1, fail
  # ---- the same place now holds a 32-bit instruction: addi a0, a0, 1
  la    t1, slot
  li    t2, 0x00150513
  sh    t2, 0(t1)
  srli  t2, t2, 16
  sh    t2, 2(t1)
  fence.i
  li    a0, 0
  li    s3, 6
  la    s4, fail
3: la   a5, 4f
  jal   ra, enter
4: addi s3, s3, -1
  bnez  s3, 3b
  bne   s0, s1, fail          # no new trap
  li    t2, 6
  bne   a0, t2, fail
  addi  s2, s2, -1
  bnez  s2, round
  li    gp, 1
  j     done
fail:
  li    gp, 3
done:
  la    t0, tohost
  sd    gp, 0(t0)
9: j    9b

  .balign 64
enter:                        # a chain of divisions stalls dispatch, so the
  li    t5, -1                # instructions at slot wait in the buffer until
  li    t6, 1                 # the predicted target has been fetched as well
  .rept 18
  div   t5, t5, t6
  .endr
  .balign 16
  .rept PAD                   # PAD halfwords: both decode slots, all offsets
  c.nop
  .endr
slot:
  .half 0x0001, 0x0001
  nop
  jr    a5

  .balign 4
trap:
  addi  s0, s0, 1
  csrr  t3, mcause
  li    t4, 1                 # instruction access fault
  bne   t3, t4, fail
  csrr  t3, mepc
  li    t4, 0x100
  bne   t3, t4, fail
  csrw  mepc, s4
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
