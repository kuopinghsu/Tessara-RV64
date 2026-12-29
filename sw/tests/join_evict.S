# The line of a store buffer entry leaves the D-cache just while the entry is being written and a store joins it (wjl and evict_now in lv_dcache.sv).
# The entry must then look for its line again; otherwise its bytes would go into the line that has taken the way.
# A store to a line that shares a way with the line of the other stores misses.  Unlike a load it does not hold up the stores behind it: these leave
# the store queue one per cycle, and the line goes in the middle of them.  They take turns between two blocks of 16 bytes: the first store of a run
# lets the entry of the other block go, and that is written while the run arrives after the next.  With runs of three stores the entry is joined in both
# cycles in which that is possible, with runs of four only in the second one, and with one and three only in the first one.  The runs are shifted
# against the miss, store by store, so that the line leaves in each step of such a write, whatever latency the memory has (up to 40 cycles).
  .option norelax
  .option norvc
  .globl _start
  .text
.macro mix r
  add   s4, s4, \r
  slli  t1, s4, 13
  xor   s4, s4, t1
  srli  t1, s4, 7
  xor   s4, s4, t1
.endm
.macro run n, o                     # n stores to one block, with new data
  addi  s4, s4, 1
  sb    s4, \o+3(s0)
  .if \n > 1
  sh    s5, \o+10(s0)
  sb    s5, \o+4(s0)
  .endif
  .if \n > 3
  sw    s4, \o+12(s0)
  .endif
.endm
.macro part a, b, turns             # runs of \a stores to the first block and \b to the second
  li    s6, 2
1:
  .irp d, 0, 1, 2, 3, 4, 5, 6, 7
  sw    s5, \d*4+32(s1)             # throws the line of the other stores out, some time later; not the bytes that they would hit by mistake
  .rept \d
  sb    s4, 20(s0)
  .endr
  .rept \turns
  run \a, 0
  run \b, 16
  .endr
  .irp o, 0, 8, 16, 24              # everything back, and the line into the cache again
  ld    a0, \o(s0)
  mix   a0
  .endr
  xor   s5, s5, s4
  .endr
  addi  s6, s6, -1
  bnez  s6, 1b
.endm
_start:
  li    s0, 0x80100000
  li    s1, 0x80200000              # the same set and the same lowest tag bits: only one of the two lines can be in the cache
  li    s4, 0x123456789
  li    s5, 0x987654321
  .irp o, 0, 8, 16, 24
  sd    s4, \o(s1)
  sd    zero, \o(s0)
  .endr
  part 3, 3, 12
  part 4, 4, 9
  part 1, 3, 18
  .irp o, 0, 8, 16, 24, 32, 40, 48, 56
  ld    a0, \o(s1)
  .endr
  li    a0, 1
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
