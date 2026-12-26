# minstret and the timer compare, which Spike does not check: their values are taken over from the core.
#   * between two reads of instret lie exactly the instructions in between, whatever commits with them
#   * a write of minstret is seen by the next instruction, and the writing instruction does not count
#   * a trap does not count the instruction that caused it, mret counts
#   * STIP follows a write of stimecmp before the next CSR instruction reads it
  .option norelax
  .globl _start
  .section .text.init, "ax"

  .macro check n                  # t1 - t0 has to be n
  addi  s1, s1, 1
  sub   t1, t1, t0
  li    t2, \n
  bne   t1, t2, fail
  .endm

_start:
  li    s7, 0                    # the registers have any value after power-up
  la    t0, trap
  csrw  mtvec, t0
  li    s0, 0x5555
  li    s1, 0
  la    s5, data
  li    s6, 50
  li    t0, 1 << 63
  csrs  menvcfg, t0               # stimecmp is on
1:
  .irp  n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 13, 21
  csrr  t0, instret               # instructions that commit in pairs
  .rept \n
  addi  s7, s7, 1
  .endr
  csrr  t1, instret
  check \n + 1

  csrr  t0, instret               # one after the other
  .rept \n
  mul   s7, s7, s0
  .endr
  csrr  t1, instret
  check \n + 1

  csrr  t0, instret               # stores, loads and a branch that is hard to predict
  .rept \n
  sd    s7, 0(s5)
  ld    s8, 0(s5)
  .endr
  srli  s7, s7, 1
  andi  s9, s7, 1
  beqz  s9, 2f
  xor   s7, s7, s0
  csrr  t1, instret
  check 2 * \n + 5
  j     3f
2:
  csrr  t1, instret
  check 2 * \n + 4
3:
  csrw  minstret, s0              # written, read at once and after n instructions
  csrr  t1, minstret
  mv    t0, s0
  check 0
  csrw  minstret, s0
  .rept \n
  addi  s7, s7, 3
  .endr
  csrr  t1, minstret
  mv    t0, s0
  check \n
  csrr  t0, instret               # ecall does not count, the 4 instructions of the handler do
  .rept \n
  addi  s7, s7, 5
  .endr
  ecall
  csrr  t1, instret
  check \n + 5
  .endr

  li    s10, 1 << 5               # STIP
  csrw  stimecmp, zero
  csrr  t0, mip
  addi  s1, s1, 1
  and   t0, t0, s10
  beqz  t0, fail
  li    t1, -1
  csrw  stimecmp, t1
  csrr  t0, mip
  addi  s1, s1, 1
  and   t0, t0, s10
  bnez  t0, fail
  csrr  t1, time                  # expires a little later: STIP must come, and not before the time
  addi  t1, t1, 3
  csrw  stimecmp, t1
4:
  csrr  t0, mip
  and   t0, t0, s10
  beqz  t0, 4b
  csrr  t0, time
  addi  s1, s1, 1
  bltu  t0, t1, fail

  addi  s5, s5, 64
  addi  s6, s6, -1
  beqz  s6, 5f
  la    t0, 1b
  jr    t0
5:
  li    a0, 1
  j     out

  .balign 4
trap:
  csrr  t6, mepc
  addi  t6, t6, 4
  csrw  mepc, t6
  mret

fail:                             # number of the check + 1: also a trap before the first check is a failure
  addi  s1, s1, 1
  slli  a0, s1, 1
  addi  a0, a0, 1
out:
  la    t0, tohost
6:
  sd    a0, 0(t0)
  j     6b

  .data
  .balign 64
data:
  .space 16384
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .balign 64
  .globl fromhost
fromhost: .dword 0
