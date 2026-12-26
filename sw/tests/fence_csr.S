# A fence also orders the read of a CSR after earlier stores to devices: for fences, a CSR read is device input.  The new value
# of mtime must be visible in time.  It once was not, because fences held back loads only (found by the architecture tests).
  .option norelax
  .globl _start
  .section .text.init, "ax"

# store to mtime, fence, read time with GAP instructions between; s2: value, far from the one before in both directions
  .macro one gap, op:vararg
  not   s3, s3
  srli  s2, s3, 20
  addi  s2, s2, \gap
  \op
  sd    s2, 0(s0)
  fence
  .rept \gap
  nop
  .endr
  csrr  t0, time
  sub   t0, t0, s2
  addi  s1, s1, 1
  bgeu  t0, s4, fail
  .endm

_start:
  la    t0, fail
  csrw  mtvec, t0
  li    s0, 0x0200bff8
  li    s1, 0
  li    s3, 0x5555555555555555
  li    s4, 2000                # ticks that the way to the device and back may take
  la    s5, data
  li    s6, 20
1:
  .irp  gap, 0, 1, 2, 3, 4, 5, 7, 12
  one   \gap, nop
  one   \gap, sd s6, 0(s5)      # with a store to memory before
  one   \gap, sd s6, 0(s0)      # with another store to the device before
  .endr
  addi  s5, s5, 512
  addi  s6, s6, -1
  bnez  s6, 1b
  li    a0, 1
  j     out
fail:                             # number of the check + 1: also a trap before the first check is a failure
  addi  s1, s1, 1
  slli  a0, s1, 1
  addi  a0, a0, 1
out:
  la    t0, tohost
2:
  sd    a0, 0(t0)
  j     2b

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
