# How long a load needs for the bytes of a store shortly before it: cycles for a round of small loops, compared with a limit.
# The values are right without any of these (see fwd.S), only the time tells whether they work:
#   1  store, load, add: the load starts before the data are in the store queue (LV_FWD_EARLY)
#   2  the same with a value of the floating point registers
#   3  a counter in memory
#   4  a store with the same offset in another page before the load: the load passes it (LV_FWD_SKIP)
#   5  two stores with late addresses, the load needs the bytes of the second one: it does not wait for the first (LV_DEP_N)
#   6  a load that has needed the bytes of a store for some rounds, and never again: it stops waiting for its address (LV_DEP_N)
#   7  two loads that need the bytes of stores with late addresses and share a place in the table of the predictor: both wait (LV_DEP_N)
# For the default sizes of the core.  A test that fails leaves its number in gp and the cycles of 256 rounds in a1.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  ROUNDS, 256

  .macro clock reg
  fence
  csrr  \reg, mcycle
  .endm

  # loop NUMBER, LIMIT, BODY: 64 rounds in which the predictors learn, then 256 that count.  s0: a page of memory; t0, ft0: the value
  # that goes round
  .macro loop number, limit, body:vararg
  li    gp, \number * 2 + 1
  li    s1, 64
  li    s2, 1
  .balign 64
.Ll\@:
  \body
  addi  s1, s1, -1
  bnez  s1, .Ll\@
  bltz  s2, .Le\@
  li    s2, -1
  li    s1, ROUNDS
  clock a0
  j     .Ll\@
.Le\@:
  clock a1
  sub   a1, a1, a0
  li    a2, \limit * ROUNDS
  bgtu  a1, a2, fail
  .endm

  .macro chain                         # store, load, add
  sd    t0, 0(s0)
  ld    t0, 0(s0)
  addi  t0, t0, 1
  .endm
  .macro fchain
  fsd   ft0, 0(s0)
  fld   ft0, 0(s0)
  fadd.d ft0, ft0, ft1
  .endm
  .macro counter
  lw    t0, 0(s0)
  addiw t0, t0, 1
  sw    t0, 0(s0)
  .endm
  .macro page                          # the address of the load depends on the last round, the one of the store does not
  and   t1, t0, x0
  add   t1, t1, s0
  sd    t0, 0(s3)
  ld    t2, 0(t1)
  add   t0, t0, t2
  .endm
  .macro second                        # the first address needs 5 multiplications, the second one 1
  mul   t1, t0, s4
  mul   t1, t1, s4
  mul   t1, t1, s4
  mul   t1, t1, s4
  mul   t1, t1, s4
  and   t1, t1, x0
  add   t1, t1, s0
  mul   t2, t0, s4
  and   t2, t2, x0
  add   t2, t2, s0
  sd    t0, 64(t1)
  sd    t0, 0(t2)
  ld    t0, 0(s0)
  addi  t0, t0, 1
  .endm
  .macro once                          # the store goes to the place of the load only while the predictors learn
  srli  t3, s2, 63
  slli  t3, t3, 6
  mul   t1, s5, s4
  mul   t1, t1, s4
  mul   t1, t1, s4
  add   t1, t1, s0
  sd    t0, 0(t1)
  ld    t2, 0(s0)
  and   t2, t2, x0
  add   s5, t2, t3
  .endm
  .macro after place                   # the address of the store needs 4 multiplications after the last load
  mul   t1, t0, s4
  mul   t1, t1, s4
  mul   t1, t1, s4
  mul   t1, t1, s4
  and   t1, t1, x0
  add   t1, t1, s0
  sd    t0, \place(t1)
  .endm
  .macro share                         # the loads are 128 bytes apart: the same place, another tag
  after 0
.Lx\@:
  ld    t0, 0(s0)
  addi  t0, t0, 1
  after 64
  .rept (128 - 9 * 4) / 4
  addi  t2, t2, 1
  .endr
.Ly\@:
  ld    t0, 64(s0)
  addi  t0, t0, 1
  .if (.Ly\@ - .Lx\@) - 128
  .error "distance of the loads"
  .endif
  .endm

_start:
  li    gp, 1
  la    t0, fail
  csrw  mtvec, t0
  li    t0, 0x2000
  csrs  mstatus, t0
  la    s0, area
  li    t0, 4096
  add   s3, s0, t0
  li    s4, 1
  li    t0, 1
  fcvt.d.l ft1, t0
  sd    x0, 0(s0)
  sd    x0, 0(s3)

  loop  1, 8, chain
  li    t0, 1
  fcvt.d.l ft0, t0
  loop  2, 12, fchain
  loop  3, 9, counter
  sd    x0, 0(s0)
  li    t0, 1
  loop  4, 15, page
  loop  5, 20, second
  li    s5, 0
  loop  6, 14, once
  .balign 1024                         # both loads in the same KiB
  loop  7, 60, share

pass:
  li    gp, 1
fail:
  la    t0, tohost
  sd    gp, 0(t0)
1:
  j     1b

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .balign 64
  .globl fromhost
fromhost: .dword 0

  .data
  .balign 4096
area:
  .fill 1024, 8, 0
