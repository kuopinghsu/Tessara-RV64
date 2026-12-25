# Many loads match a store by the offset in the page, but the store goes to another
# page.  They must wait until it has left the store queue and must not take all issue
# slots: an older store still needs one for its address, and nothing commits before.
#     div  t5 = 4096       slow, keeps the older store waiting
#     sd   0(p + t5 + 64)  older store, address known late
#     sd   0(p + 4096)     store to the same offset in the next page
#     14 x ld 0(p)
# (Found by random programs with many memory operations.)
  .option norelax
  .globl _start
  .text
_start:
  la    s0, buf
  li    s4, 4096
  li    s1, 0x1111
  li    s2, 0x2222
  li    s5, 20                # rounds
  add   s6, s0, s4
  li    s8, 0x100000003
  mul   s7, s8, s4            # s7 / s8 = 4096
round:
  addi  s1, s1, 1
  addi  s2, s2, 3
  sd    s1, 0(s0)
  fence
  div   t5, s7, s8            # 4096, three times slowly
  mul   t5, t5, s8
  div   t5, t5, s8
  mul   t5, t5, s8
  div   t5, t5, s8
  add   t5, t5, s0
  sd    s1, 64(t5)
  sd    s2, 0(s6)
  .irp r, t0, t1, t2, t3, t4, t6, a0, a1, a2, a3, a4, a5, a6, a7
  ld    \r, 0(s0)
  .endr
  .irp r, t0, t1, t2, t3, t4, t6, a0, a1, a2, a3, a4, a5, a6, a7
  bne   \r, s1, fail
  .endr
  ld    t0, 0(s6)
  bne   t0, s2, fail
  addi  s5, s5, -1
  bnez  s5, round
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
  .bss
  .balign 4096
buf: .space 8192
