# A load takes its data from store A; a younger store B to the same address gets
# its address only after A has left the store queue.  The load must be repeated.
#     div  t5 = p          keeps A from committing before the load has run
#     sd   a, 0(p)         A
#     k x  addi t5, t5, 0  address of B, k cycles after the division
#     sd   b, 0(t5)        B
#     ld   t4, 0(p)        must return b
# (Found by the ISA and random tests with two load ports.)
  .option norelax
  .globl _start
  .text
_start:
  la    s0, buf
  li    s1, 0x1111
  li    s2, 0x2222
  li    s3, 1
  li    s4, 3                 # rounds
round:
  .set k, 0
  .rept 40
  .balign 32
  addi  s1, s1, 16
  addi  s2, s2, 16
  fence
  div   t5, s0, s3
  sd    s1, 0(s0)
  .rept k
  addi  t5, t5, 0
  .endr
  sd    s2, 0(t5)
  ld    t4, 0(s0)
  bne   t4, s2, fail
  fence                       # the same with a part of the data and other loads around
  div   t5, s0, s3
  sw    s1, 20(s0)
  ld    t1, 8(s0)
  .rept k
  addi  t5, t5, 0
  .endr
  sh    s2, 20(t5)
  lhu   t4, 20(s0)
  ld    t2, 24(s0)
  zext.h t3, s2
  bne   t4, t3, fail
  .set k, k + 1
  .endr
  addi  s4, s4, -1
  bnez  s4, round
  li    gp, 1
  j     done
fail:
  li    gp, 3
done:
  la    t0, tohost
  sd    gp, 0(t0)
9: j    9b

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 64
buf: .fill 16, 8, 0
