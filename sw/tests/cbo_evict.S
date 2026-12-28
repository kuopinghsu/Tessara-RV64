# cbo.clean writes a dirty line back and keeps it.  A store changes it again, and it leaves the D-cache while the first write is still on its way:
# the second write must not start before the first one has ended, because the bus keeps no order between writes with different IDs (evict_now in
# lv_dcache.sv).  Otherwise the memory may end up with the old data.  tb_top reports two open writes of one line, and with --mix it swaps them; then
# the loads at the end get another value than those of Spike.
# In every second round another line is cleaned before, so that the line uses the other evict buffer.  The rounds differ in the time between the store and
# the misses that push the line out.
  .option norelax
  .option norvc
  .globl _start
  .text
#define SETS 64
.macro clean r
  .insn i 0x0f, 2, x0, \r, 1
.endm
.macro round d, other
  li    s0, 0x80100000
  li    s1, SETS
1:
  li    t4, 4096                    # the other lines of the same set
  add   a1, s0, t4
  add   a2, a1, t4
  add   a3, a2, t4
  add   a4, a3, t4
  add   a5, a4, t4
  add   a6, a5, t4
  add   a7, a6, t4
  xori  s3, s0, 0x400               # a line of another set
  addi  s4, s4, 1
  sd    s4, 0(s0)
  .if \other
  sd    s4, 24(s3)
  .endif
  ld    t1, 0(a1)
  ld    t1, 0(a2)
  ld    t1, 0(a3)
  fence
  .if \other
  clean s3
  .endif
  clean s0
  .rept \d
  mul   t2, t2, s4
  .endr
  addi  s4, s4, 1
  sd    s4, 0(s0)                   # dirty again
  sw    s4, 60(s0)
  ld    t1, 0(a4)                   # four misses
  ld    t1, 0(a5)
  ld    t1, 0(a6)
  ld    t1, 0(a7)
  addi  s0, s0, 64
  addi  s1, s1, -1
  bnez  s1, 1b
  fence
  li    s0, 0x80100000              # what has the memory got?
  li    s1, SETS
2:
  ld    t1, 0(s0)
  lw    t3, 60(s0)
  ld    t2, 24(s0)
  addi  s0, s0, 64
  addi  s1, s1, -1
  bnez  s1, 2b
.endm
_start:
  la    t0, bad
  csrw  mtvec, t0
  li    s4, 0x1000
  li    t2, 1
  round 0, 0
  round 0, 1
  round 6, 0
  round 6, 1
  round 20, 0
  round 20, 1
  li    a0, 1
end:
  la    t0, tohost
  sd    a0, 0(t0)
  j     end
  .balign 4
bad:
  li    a0, 3
  j     end
  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
