# Stores that meet an entry of the store buffer while it is being written into the D-cache: they join it, and the entry is
# written once more.  Two blocks of 16 bytes take turns, so that each store lets the entry of the other block go.  The distance
# between the stores changes from group to group, so they arrive in every step of the write.
# In the second part a load needs the way of this line and throws it out, some time before or after such writes (join_evict.S does it in
# the middle of them).  In the third one cbo.flush comes right after the stores: it has to wait until the entries have been written, also
# for the second time.  All bytes are read back every time, by loads of another size as well.
  .option norelax
  .option norvc
  .globl _start
  .text

.macro wait n                       # one cycle each
  .rept \n
  addi  t0, t0, 0
  .endr
.endm

.macro mix r                        # everything that is read decides about the next values
  add   s4, s4, \r
  slli  t1, s4, 13
  xor   s4, s4, t1
  srli  t1, s4, 7
  xor   s4, s4, t1
.endm

.macro turns n                      # n: cycles between two stores
  sb    s4, 3(s0)
  wait  \n
  sh    s5, 18(s0)
  wait  \n
  sb    s5, 4(s0)
  wait  \n
  sw    s4, 28(s0)
  wait  \n
  sh    s4, 14(s0)
  wait  \n
  sb    s5, 17(s0)
  wait  \n
  sd    s5, 0(s0)
  wait  \n
  sb    s4, 16(s0)
  wait  \n
  sb    s4, 7(s0)
  wait  \n
  sd    s4, 24(s0)
  wait  \n
  sw    s5, 8(s0)
.endm

.macro back                         # all 32 bytes, and two of them alone
  lbu   a4, 7(s0)
  ld    a0, 0(s0)
  ld    a1, 8(s0)
  lhu   a5, 18(s0)
  ld    a2, 16(s0)
  ld    a3, 24(s0)
  .irp r, a0, a1, a2, a3, a4, a5
  mix   \r
  .endr
  xor   s5, s5, s4
.endm

_start:
  li    s0, 0x80100000
  li    s1, 0x80200000              # the same set and the same lowest tag bits: only one of the two lines can be in the cache
  li    s4, 0x123456789
  li    s5, 0x987654321
  li    t0, 0
  .irp o, 0, 8, 16, 24
  sd    zero, \o(s0)
  sd    s4, \o(s1)
  .endr
# Each part is a loop of its own that fits into the instruction cache.
.macro part_two l:vararg            # l: cycles between the load that needs the way and the stores
  li    s6, 5
1:
  .irp d, \l
  ld    a6, 0(s1)                   # throws the line of the stores out
  wait  \d
  turns 1
  turns 0
  back
  ld    a6, 8(s1)
  wait  \d
  turns 0
  turns 2
  turns 1
  turns 0
  sd    a6, 16(s1)                  # and this one brings the other line back, with a store
  turns 1
  back
  .endr
  addi  s6, s6, -1
  bnez  s6, 1b
.endm

  li    s6, 5                       # part one: the line stays in the cache
1:
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8
  turns \n
  back
  turns \n
  turns \n
  back
  .endr
  addi  s6, s6, -1
  bnez  s6, 1b

  part_two 0, 1, 2, 3, 4, 5, 6, 7
  part_two 8, 9, 10, 11, 12, 13, 14, 15
  part_two 16, 18, 20, 22, 24, 26, 28, 30

  li    s6, 5                       # part three
1:
  .irp n, 0, 1, 2, 3, 4, 5
  turns \n
  .word 0x0024200f                  # cbo.flush (s0)
  turns \n
  back
  .word 0x0024200f
  back
  .endr
  addi  s6, s6, -1
  bnez  s6, 1b

  li    a0, 1                       # passed: the values have been compared with Spike
  la    t0, tohost
  sd    a0, 0(t0)
1:  j   1b

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
