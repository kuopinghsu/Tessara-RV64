# Zfhmin: loads, stores and moves of half-precision numbers, and their conversions from and to single and double precision.
# All results are written down here, so the test does not depend on Spike.
  .option arch, +zfhmin
  .option norelax
  .option norvc                         # every instruction has 32 bits: the trap handler steps over it
  .equ  H2S, 0
  .equ  H2D, 1
  .equ  S2H, 2
  .equ  D2H, 3
  .equ  BOX, 0xffffffffffff0000
  .globl _start
  .section .text.init, "ax"

  .macro check reg, val:vararg
  addi  s1, s1, 1
  li    t6, \val
  bne   \reg, t6, fail
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, 0x6000
  csrs  mstatus, t0
  la    a0, data
  li    s7, 3                           # again with warm caches and trained predictors
again:
  li    s0, 0                           # exceptions
  li    s1, 0                           # number of the last check, reported if something is wrong
  li    s2, 0                           # cause of the exceptions that are expected, 0: none
  csrw  fcsr, x0

# ---- moves: to a register with a box of ones, from a register with the sign and whatever the upper bits are
  li    a2, 0x123456789abc8765
  fmv.h.x fa0, a2
  fmv.x.d a1, fa0
  check a1, 0xffffffffffff8765
  fmv.x.h a1, fa0
  check a1, 0xffffffffffff8765
  li    a2, 0xfffffffffffe7654
  fmv.h.x fa0, a2
  fmv.x.d a1, fa0
  check a1, 0xffffffffffff7654
  fmv.x.h a1, fa0
  check a1, 0x7654
  fmv.x.w a1, fa0
  check a1, 0xffffffffffff7654
  fmv.d.x fa0, a2
  fmv.x.h a1, fa0
  check a1, 0x7654

# ---- loads from every place of the eight bytes, with and without the sign bit
  .irp  o, 0, 2, 4, 6
  flh   fa0, \o(a0)
  fmv.x.d a1, fa0
  check a1, BOX | 0x8001 + \o * 0x1000
  flh   fa0, 8 + \o(a0)
  fmv.x.d a1, fa0
  check a1, BOX | 0x7ffe - \o * 0x1000
  .endr

# ---- stores: sixteen bits, the others stay; taken from memory, and by a load right behind the store
  li    a2, 0x1111222233334444
  li    a3, 0x5555666677778888          # a register that is not boxed
  fmv.d.x fa0, a3
  .irp  o, 0, 2, 4, 6
  sd    a2, 16(a0)
  fsh   fa0, 16 + \o(a0)
  fence
  ld    a1, 16(a0)
  check a1, (0x1111222233334444 & ~(0xffff << (\o * 8))) | (0x8888 << (\o * 8))
  sd    a3, 24(a0)
  sd    a2, 24(a0)
  fsh   fa0, 24 + \o(a0)
  ld    a1, 24(a0)
  check a1, (0x1111222233334444 & ~(0xffff << (\o * 8))) | (0x8888 << (\o * 8))
  .endr

# ---- a load takes its data from the store before it.  Every pair has a number of its own, so old data are found
  .macro pair o
  li    a2, 0x89ab0000 + \@
  fmv.h.x fa2, a2
  fsh   fa2, \o(a0)                     # fsh to flh
  flh   fa1, \o(a0)
  fmv.x.d a1, fa1
  check a1, BOX | \@
  li    a2, 0x3000 + \@
  sh    a2, \o(a0)                      # sh to flh
  flh   fa1, \o(a0)
  fmv.x.d a1, fa1
  check a1, BOX | 0x3000 + \@
  li    a2, 0x9000 + \@
  fmv.h.x fa2, a2
  fsh   fa2, \o(a0)                     # fsh to lhu and lh
  lhu   a1, \o(a0)
  lh    a3, \o(a0)
  check a1, 0x9000 + \@
  check a3, 0xffffffffffff9000 + \@
  li    a2, (0xa000 + \@) << ((\o & 7) * 8)
  sd    a2, \o & ~7(a0)                 # sd to flh
  flh   fa1, \o(a0)
  fmv.x.d a1, fa1
  check a1, BOX | 0xa000 + \@
  li    a2, (0x4000 + \@) << ((\o & 7) * 8)
  fmv.d.x fa2, a2
  fsd   fa2, \o & ~7(a0)                # fsd to flh
  flh   fa1, \o(a0)
  fmv.x.d a1, fa1
  check a1, BOX | 0x4000 + \@
  li    a2, (0xb000 + \@) << ((\o & 3) * 8)
  fmv.w.x fa2, a2
  fsw   fa2, \o & ~3(a0)                # fsw to flh
  flh   fa1, \o(a0)
  fmv.x.d a1, fa1
  check a1, BOX | 0xb000 + \@
  li    a2, 0x50 + \@
  li    a3, 0xc5
  sb    a2, \o(a0)                      # two bytes to flh
  sb    a3, \o + 1(a0)
  flh   fa1, \o(a0)
  fmv.x.d a1, fa1
  check a1, BOX | 0xc550 + \@
  .endm
  .irp  o, 32, 34, 36, 38, 94, 126
  pair  \o
  .endr
  li    a2, 0xc001                      # four stores to one load
  fmv.h.x fa2, a2
  li    a2, 0x4002
  fmv.h.x fa3, a2
  fsh   fa2, 40(a0)
  fsh   fa3, 42(a0)
  fsh   fa3, 44(a0)
  fsh   fa2, 46(a0)
  fld   fa1, 40(a0)
  fmv.x.d a1, fa1
  check a1, 0xc00140024002c001
  fsh   fa3, 44(a0)                     # and one that has only a part of it
  fsh   fa3, 46(a0)
  flw   fa1, 44(a0)
  fmv.x.d a1, fa1
  check a1, 0xffffffff40024002
  li    a2, 0x3ff8000000000000          # 1.5 through all of them, one waits for the other
  fmv.d.x fa1, a2
  fcvt.h.d fa1, fa1
  fsh   fa1, 48(a0)
  flh   fa2, 48(a0)
  fcvt.s.h fa2, fa2
  fcvt.h.s fa2, fa2
  fsh   fa2, 50(a0)
  lhu   a1, 50(a0)
  fmv.h.x fa3, a1
  fcvt.d.h fa3, fa3
  fmv.x.d a1, fa3
  check a1, 0x3ff8000000000000
  frflags a1
  check a1, 0

# ---- conversions: the rounding mode in the instruction and another one in frm, then the one in frm
  la    s3, table
  la    s4, tabend
  la    s5, stubs
1:
  lbu   a2, 24(s3)
  lbu   a3, 25(s3)
  lbu   a6, 26(s3)
  ld    a4, 0(s3)
  ld    a5, 8(s3)
  addi  s1, s1, 1
  fmv.d.x fa0, a4
  fmv.d.x fa1, a4
  slli  t0, a2, 6
  add   t0, t0, s5
  sh3add t1, a3, t0
  xori  t2, a3, 1
  andi  t2, t2, 3
  slli  t2, t2, 5
  csrw  fcsr, t2
  jalr  t1
  frflags a1
  bne   a1, a6, fail
  fmv.x.d a1, fa0
  bne   a1, a5, fail
  slli  t2, a3, 5
  csrw  fcsr, t2
  fmv.d fa0, fa1
  jalr  5 * 8(t0)
  frflags a1
  bne   a1, a6, fail
  fmv.x.d a1, fa0
  bne   a1, a5, fail
  addi  s3, s3, 32
  bltu  s3, s4, 1b
  csrw  fcsr, x0

# ---- reserved rounding modes, also where nothing is rounded: in the instruction and in frm
  li    s0, 0
  li    s2, 2
  .irp  rm, 5, 6
  .insn r 0x53, \rm, 0x20, fa0, fa1, f2 # fcvt.s.h
  .insn r 0x53, \rm, 0x21, fa0, fa1, f2 # fcvt.d.h
  .insn r 0x53, \rm, 0x22, fa0, fa1, f0 # fcvt.h.s
  .insn r 0x53, \rm, 0x22, fa0, fa1, f1 # fcvt.h.d
  .endr
  check s0, 8
  .irp  rm, 5, 6, 7
  fsrmi \rm
  .insn r 0x53, 7, 0x20, fa0, fa1, f2
  .insn r 0x53, 7, 0x21, fa0, fa1, f2
  .insn r 0x53, 7, 0x22, fa0, fa1, f0
  .insn r 0x53, 7, 0x22, fa0, fa1, f1
  .endr
  check s0, 20
  li    s2, 0                           # the others do not look at it
  li    a2, 0x3c00
  fmv.h.x fa1, a2
  fsh   fa1, 48(a0)
  flh   fa2, 48(a0)
  fmv.x.h a1, fa2
  check a1, 0x3c00
  fcvt.s.h fa2, fa1
  fmv.x.w a1, fa2
  check a1, 0x3f800000
  fsrmi 0

# ---- what needs more than Zfhmin is illegal
  .macro bad f5, rs2, f3, op=0x53, fmt=2
  .word \op | \fmt << 25 | \f5 << 27 | \rs2 << 20 | \f3 << 12 | 11 << 15 | 10 << 7
  .set  nbad, nbad + 1
  .endm
  .set  nbad, 0
  li    s0, 0
  li    s2, 2
  .irp  f5, 0, 1, 2, 3                  # fadd.h, fsub.h, fmul.h, fdiv.h
  bad   \f5, 12, 0
  .endr
  bad   11, 0, 0                        # fsqrt.h
  .irp  f3, 0, 1, 2, 3                  # fsgnj.h, fsgnjn.h, fsgnjx.h; fmin.h, fmax.h, fminm.h, fmaxm.h
  bad   4, 12, \f3
  bad   5, 12, \f3
  .endr
  .irp  f3, 0, 1, 2, 4, 5               # fle.h, flt.h, feq.h, fleq.h, fltq.h
  bad   20, 12, \f3
  .endr
  .irp  rs2, 0, 1, 2, 3                 # from and to integers
  bad   24, \rs2, 0
  bad   26, \rs2, 0
  .endr
  bad   28, 0, 1                        # fclass.h
  bad   28, 1, 0                        # fmv.x.h and fmv.h.x with another number in rs2, fli.h
  bad   30, 2, 0
  bad   30, 1, 0
  .irp  rs2, 2, 3, 4, 5, 6, 8           # fcvt.h.h, fcvt.h.q, fround.h, froundnx.h, fcvt.h.bf16, fcvt.bf16.s
  bad   8, \rs2, 0
  .endr
  .irp  op, 0x43, 0x47, 0x4b, 0x4f      # fmadd.h, fmsub.h, fnmsub.h, fnmadd.h
  bad   13, 12, 0, \op
  .endr
  bad   8, 6, 0, 0x53, 0                # fcvt.s.bf16
  bad   8, 3, 0, 0x53, 0                # quadruple precision: fcvt.s.q, fcvt.d.q, fcvt.q.h, fmv.x.q, flq, fsq
  bad   8, 3, 0, 0x53, 1
  bad   8, 2, 0, 0x53, 3
  bad   28, 0, 0, 0x53, 3
  bad   0, 0, 4, 0x07, 0
  bad   0, 0, 4, 0x27, 0
  bad   0, 0, 0, 0x07, 1                # loads and stores of a vector
  bad   0, 0, 0, 0x27, 1
  bad   8, 0, 0, 0x53, 0                # fcvt.s.s, fcvt.d.d
  bad   8, 1, 0, 0x53, 1
  check s0, nbad

# ---- an address that is not a multiple of two; the last one lies in two lines
  .irp  o, 1, 3, 5, 7, 63
  li    s2, 4
  addi  s6, a0, \o
  flh   fa0, \o(a0)
  li    s2, 6
  fsh   fa0, \o(a0)
  .endr
  check s0, nbad + 10

# ---- mstatus.FS: off, then clean.  Only what writes a register makes it dirty
  li    t0, 0x6000
  csrc  mstatus, t0
  li    s0, 0
  li    s2, 2
  flh   fa0, 0(a0)
  fsh   fa0, 0(a0)
  fmv.x.h a1, fa0
  fmv.h.x fa0, a1
  fcvt.s.h fa0, fa0
  fcvt.d.h fa0, fa0
  fcvt.h.s fa0, fa0
  fcvt.h.d fa0, fa0
  check s0, 8
  li    s2, 0
  .macro state want, insn:vararg
  li    t0, 0x6000
  csrc  mstatus, t0
  li    t0, 0x4000
  csrs  mstatus, t0
  \insn
  csrr  a1, mstatus
  li    t0, 0x8000000000006000
  and   a1, a1, t0
  check a1, \want
  .endm
  .equ  CLEAN, 0x4000
  .equ  DIRTY, 0x8000000000006000
  state CLEAN, fsh fa1, 48(a0)
  state CLEAN, fmv.x.h a1, fa1
  state DIRTY, flh fa1, 48(a0)
  state DIRTY, fmv.h.x fa1, a2
  state DIRTY, fcvt.s.h fa0, fa1
  state DIRTY, fcvt.d.h fa0, fa1
  state DIRTY, fcvt.h.s fa0, fa1
  state DIRTY, fcvt.h.d fa0, fa1

  addi  s7, s7, -1
  bnez  s7, again
  li    a0, 1
  j     exit
fail:
  slli  a0, s1, 1
  ori   a0, a0, 1
  li    t0, 1
  bne   a0, t0, exit
  li    a0, 0xffff                      # never report success from here
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

# eight for every conversion: the rounding modes, then the one in frm.  The assembler takes none for the widening ones
  .macro stub f7, rs2
  .irp  rm, 0, 1, 2, 3, 4, 7, 7, 7
  .insn r 0x53, \rm, \f7, fa0, fa0, \rs2
  ret
  .endr
  .endm
  .p2align 6
stubs:
  stub  0x20, f2                        # fcvt.s.h
  stub  0x21, f2                        # fcvt.d.h
  stub  0x22, f0                        # fcvt.h.s
  stub  0x22, f1                        # fcvt.h.d

# compare cause and value, continue behind the instruction
  .p2align 2
trap:
  addi  s0, s0, 1
  beqz  s2, fail
  csrr  t0, mcause
  bne   t0, s2, fail
  csrr  t0, mepc
  lw    t1, 0(t0)
  addi  t0, t0, 4
  csrw  mepc, t0
  li    t2, 2                           # mtval: the instruction or the address
  beq   s2, t2, 1f
  mv    t1, s6
1:
  zext.w t1, t1
  csrr  t2, mtval
  zext.w t2, t2
  bne   t1, t2, fail
  mret

  .data
  .p2align 6
data:
  .half 0x8001, 0xa001, 0xc001, 0xe001  # 0x8001 + 0x1000 * offset
  .half 0x7ffe, 0x5ffe, 0x3ffe, 0x1ffe
  .fill 30, 8, 0x3ff0000000000000

# conversion, rounding mode, operand, result, flags
  .macro row op, rm, a, y, f
  .dword \a, \y, 0
  .byte  \op, \rm, \f, 0, 0, 0, 0, 0
  .endm
table:
  row   D2H, 0, 0x3ff0000000000000, 0xffffffffffff3c00, 0x00   # 1
  row   D2H, 2, 0x8000000000000000, 0xffffffffffff8000, 0x00   # -0
  row   D2H, 3, 0x40effc0000000000, 0xffffffffffff7bff, 0x00   # the largest number
  row   D2H, 0, 0x40effdffffffffff, 0xffffffffffff7bff, 0x01   # just below the middle to 2**16
  row   D2H, 1, 0x40effdffffffffff, 0xffffffffffff7bff, 0x01
  row   D2H, 2, 0x40effdffffffffff, 0xffffffffffff7bff, 0x01
  row   D2H, 3, 0x40effdffffffffff, 0xffffffffffff7c00, 0x05
  row   D2H, 4, 0x40effdffffffffff, 0xffffffffffff7bff, 0x01
  row   D2H, 0, 0x40effe0000000000, 0xffffffffffff7c00, 0x05   # the middle: overflow if rounded up
  row   D2H, 1, 0x40effe0000000000, 0xffffffffffff7bff, 0x01
  row   D2H, 2, 0x40effe0000000000, 0xffffffffffff7bff, 0x01
  row   D2H, 3, 0x40effe0000000000, 0xffffffffffff7c00, 0x05
  row   D2H, 4, 0x40effe0000000000, 0xffffffffffff7c00, 0x05
  row   D2H, 0, 0xc0f0000000000000, 0xfffffffffffffc00, 0x05   # -2**16: always an overflow
  row   D2H, 1, 0xc0f0000000000000, 0xfffffffffffffbff, 0x05
  row   D2H, 2, 0xc0f0000000000000, 0xfffffffffffffc00, 0x05
  row   D2H, 3, 0xc0f0000000000000, 0xfffffffffffffbff, 0x05
  row   D2H, 4, 0xc0f0000000000000, 0xfffffffffffffc00, 0x05
  row   D2H, 0, 0x3ff0020000000000, 0xffffffffffff3c00, 0x01   # 1 and half a unit
  row   D2H, 1, 0x3ff0020000000000, 0xffffffffffff3c00, 0x01
  row   D2H, 2, 0x3ff0020000000000, 0xffffffffffff3c00, 0x01
  row   D2H, 3, 0x3ff0020000000000, 0xffffffffffff3c01, 0x01
  row   D2H, 4, 0x3ff0020000000000, 0xffffffffffff3c01, 0x01
  row   D2H, 0, 0xbff0060000000000, 0xffffffffffffbc02, 0x01   # -1 and one and a half
  row   D2H, 1, 0xbff0060000000000, 0xffffffffffffbc01, 0x01
  row   D2H, 2, 0xbff0060000000000, 0xffffffffffffbc02, 0x01
  row   D2H, 3, 0xbff0060000000000, 0xffffffffffffbc01, 0x01
  row   D2H, 4, 0xbff0060000000000, 0xffffffffffffbc02, 0x01
  row   D2H, 1, 0x3f10000000000000, 0xffffffffffff0400, 0x00   # the smallest normal number
  row   D2H, 0, 0x3f0ffdffffffffff, 0xffffffffffff0400, 0x03   # below it, also with 11 bits: tiny
  row   D2H, 1, 0x3f0ffdffffffffff, 0xffffffffffff03ff, 0x03
  row   D2H, 2, 0x3f0ffdffffffffff, 0xffffffffffff03ff, 0x03
  row   D2H, 3, 0x3f0ffdffffffffff, 0xffffffffffff0400, 0x01
  row   D2H, 4, 0x3f0ffdffffffffff, 0xffffffffffff0400, 0x03
  row   D2H, 0, 0x3f0ffe0000000000, 0xffffffffffff0400, 0x01   # rounded up to 11 bits it is equal: not tiny
  row   D2H, 1, 0x3f0ffe0000000000, 0xffffffffffff03ff, 0x03
  row   D2H, 2, 0x3f0ffe0000000000, 0xffffffffffff03ff, 0x03
  row   D2H, 3, 0x3f0ffe0000000000, 0xffffffffffff0400, 0x01
  row   D2H, 4, 0x3f0ffe0000000000, 0xffffffffffff0400, 0x01
  row   D2H, 0, 0x3f0ffc0000000000, 0xffffffffffff0400, 0x03   # has 11 bits: tiny, even if the result is normal
  row   D2H, 1, 0x3f0ffc0000000000, 0xffffffffffff03ff, 0x03
  row   D2H, 2, 0x3f0ffc0000000000, 0xffffffffffff03ff, 0x03
  row   D2H, 3, 0x3f0ffc0000000000, 0xffffffffffff0400, 0x03
  row   D2H, 4, 0x3f0ffc0000000000, 0xffffffffffff0400, 0x03
  row   D2H, 0, 0xbe88000000000000, 0xffffffffffff8003, 0x00   # subnormal and exact
  row   D2H, 0, 0xbe60000000000000, 0xffffffffffff8000, 0x03   # half of the smallest number
  row   D2H, 1, 0xbe60000000000000, 0xffffffffffff8000, 0x03
  row   D2H, 2, 0xbe60000000000000, 0xffffffffffff8001, 0x03
  row   D2H, 3, 0xbe60000000000000, 0xffffffffffff8000, 0x03
  row   D2H, 4, 0xbe60000000000000, 0xffffffffffff8001, 0x03
  row   D2H, 0, 0x3e60000000000001, 0xffffffffffff0001, 0x03
  row   D2H, 0, 0x3c30000000000000, 0xffffffffffff0000, 0x03   # far below it
  row   D2H, 1, 0x3c30000000000000, 0xffffffffffff0000, 0x03
  row   D2H, 2, 0x3c30000000000000, 0xffffffffffff0000, 0x03
  row   D2H, 3, 0x3c30000000000000, 0xffffffffffff0001, 0x03
  row   D2H, 4, 0x3c30000000000000, 0xffffffffffff0000, 0x03
  row   D2H, 0, 0x0000000000000001, 0xffffffffffff0000, 0x03   # smallest number of the wide format
  row   D2H, 3, 0x0000000000000001, 0xffffffffffff0001, 0x03
  row   D2H, 1, 0xfff0000000000000, 0xfffffffffffffc00, 0x00   # infinite, NaN, signalling NaN
  row   D2H, 0, 0xfff8000000001234, 0xffffffffffff7e00, 0x00
  row   D2H, 0, 0xfff0000000000001, 0xffffffffffff7e00, 0x10
  row   S2H, 0, 0xffffffff3f800000, 0xffffffffffff3c00, 0x00   # 1
  row   S2H, 2, 0xffffffff80000000, 0xffffffffffff8000, 0x00   # -0
  row   S2H, 3, 0xffffffff477fe000, 0xffffffffffff7bff, 0x00   # the largest number
  row   S2H, 0, 0xffffffff477fefff, 0xffffffffffff7bff, 0x01   # just below the middle to 2**16
  row   S2H, 1, 0xffffffff477fefff, 0xffffffffffff7bff, 0x01
  row   S2H, 2, 0xffffffff477fefff, 0xffffffffffff7bff, 0x01
  row   S2H, 3, 0xffffffff477fefff, 0xffffffffffff7c00, 0x05
  row   S2H, 4, 0xffffffff477fefff, 0xffffffffffff7bff, 0x01
  row   S2H, 0, 0xffffffff477ff000, 0xffffffffffff7c00, 0x05   # the middle: overflow if rounded up
  row   S2H, 1, 0xffffffff477ff000, 0xffffffffffff7bff, 0x01
  row   S2H, 2, 0xffffffff477ff000, 0xffffffffffff7bff, 0x01
  row   S2H, 3, 0xffffffff477ff000, 0xffffffffffff7c00, 0x05
  row   S2H, 4, 0xffffffff477ff000, 0xffffffffffff7c00, 0x05
  row   S2H, 0, 0xffffffffc7800000, 0xfffffffffffffc00, 0x05   # -2**16: always an overflow
  row   S2H, 1, 0xffffffffc7800000, 0xfffffffffffffbff, 0x05
  row   S2H, 2, 0xffffffffc7800000, 0xfffffffffffffc00, 0x05
  row   S2H, 3, 0xffffffffc7800000, 0xfffffffffffffbff, 0x05
  row   S2H, 4, 0xffffffffc7800000, 0xfffffffffffffc00, 0x05
  row   S2H, 0, 0xffffffff3f801000, 0xffffffffffff3c00, 0x01   # 1 and half a unit
  row   S2H, 1, 0xffffffff3f801000, 0xffffffffffff3c00, 0x01
  row   S2H, 2, 0xffffffff3f801000, 0xffffffffffff3c00, 0x01
  row   S2H, 3, 0xffffffff3f801000, 0xffffffffffff3c01, 0x01
  row   S2H, 4, 0xffffffff3f801000, 0xffffffffffff3c01, 0x01
  row   S2H, 0, 0xffffffffbf803000, 0xffffffffffffbc02, 0x01   # -1 and one and a half
  row   S2H, 1, 0xffffffffbf803000, 0xffffffffffffbc01, 0x01
  row   S2H, 2, 0xffffffffbf803000, 0xffffffffffffbc02, 0x01
  row   S2H, 3, 0xffffffffbf803000, 0xffffffffffffbc01, 0x01
  row   S2H, 4, 0xffffffffbf803000, 0xffffffffffffbc02, 0x01
  row   S2H, 1, 0xffffffff38800000, 0xffffffffffff0400, 0x00   # the smallest normal number
  row   S2H, 0, 0xffffffff387fefff, 0xffffffffffff0400, 0x03   # below it, also with 11 bits: tiny
  row   S2H, 1, 0xffffffff387fefff, 0xffffffffffff03ff, 0x03
  row   S2H, 2, 0xffffffff387fefff, 0xffffffffffff03ff, 0x03
  row   S2H, 3, 0xffffffff387fefff, 0xffffffffffff0400, 0x01
  row   S2H, 4, 0xffffffff387fefff, 0xffffffffffff0400, 0x03
  row   S2H, 0, 0xffffffff387ff000, 0xffffffffffff0400, 0x01   # rounded up to 11 bits it is equal: not tiny
  row   S2H, 1, 0xffffffff387ff000, 0xffffffffffff03ff, 0x03
  row   S2H, 2, 0xffffffff387ff000, 0xffffffffffff03ff, 0x03
  row   S2H, 3, 0xffffffff387ff000, 0xffffffffffff0400, 0x01
  row   S2H, 4, 0xffffffff387ff000, 0xffffffffffff0400, 0x01
  row   S2H, 0, 0xffffffff387fe000, 0xffffffffffff0400, 0x03   # has 11 bits: tiny, even if the result is normal
  row   S2H, 1, 0xffffffff387fe000, 0xffffffffffff03ff, 0x03
  row   S2H, 2, 0xffffffff387fe000, 0xffffffffffff03ff, 0x03
  row   S2H, 3, 0xffffffff387fe000, 0xffffffffffff0400, 0x03
  row   S2H, 4, 0xffffffff387fe000, 0xffffffffffff0400, 0x03
  row   S2H, 0, 0xffffffffb4400000, 0xffffffffffff8003, 0x00   # subnormal and exact
  row   S2H, 0, 0xffffffffb3000000, 0xffffffffffff8000, 0x03   # half of the smallest number
  row   S2H, 1, 0xffffffffb3000000, 0xffffffffffff8000, 0x03
  row   S2H, 2, 0xffffffffb3000000, 0xffffffffffff8001, 0x03
  row   S2H, 3, 0xffffffffb3000000, 0xffffffffffff8000, 0x03
  row   S2H, 4, 0xffffffffb3000000, 0xffffffffffff8001, 0x03
  row   S2H, 0, 0xffffffff33000001, 0xffffffffffff0001, 0x03
  row   S2H, 0, 0xffffffff21800000, 0xffffffffffff0000, 0x03   # far below it
  row   S2H, 1, 0xffffffff21800000, 0xffffffffffff0000, 0x03
  row   S2H, 2, 0xffffffff21800000, 0xffffffffffff0000, 0x03
  row   S2H, 3, 0xffffffff21800000, 0xffffffffffff0001, 0x03
  row   S2H, 4, 0xffffffff21800000, 0xffffffffffff0000, 0x03
  row   S2H, 0, 0xffffffff00000001, 0xffffffffffff0000, 0x03   # smallest number of the wide format
  row   S2H, 3, 0xffffffff00000001, 0xffffffffffff0001, 0x03
  row   S2H, 1, 0xffffffffff800000, 0xfffffffffffffc00, 0x00   # infinite, NaN, signalling NaN
  row   S2H, 0, 0xffffffffffc01234, 0xffffffffffff7e00, 0x00
  row   S2H, 0, 0xffffffff7f800001, 0xffffffffffff7e00, 0x10
  row   S2H, 0, 0xfffffffe3f800000, 0xffffffffffff7e00, 0x00   # not boxed: a quiet NaN
  row   S2H, 0, 0x3ff0000000000000, 0xffffffffffff7e00, 0x00
  row   H2S, 0, 0xffffffffffff3c00, 0xffffffff3f800000, 0x00   # 1
  row   H2S, 0, 0xffffffffffff8000, 0xffffffff80000000, 0x00   # -0
  row   H2S, 0, 0xffffffffffff7bff, 0xffffffff477fe000, 0x00   # the largest number
  row   H2S, 0, 0xffffffffffff8400, 0xffffffffb8800000, 0x00   # the smallest normal one
  row   H2S, 0, 0xffffffffffff83ff, 0xffffffffb87fc000, 0x00   # subnormal ones
  row   H2S, 0, 0xffffffffffff0200, 0xffffffff38000000, 0x00
  row   H2S, 0, 0xffffffffffff0001, 0xffffffff33800000, 0x00
  row   H2S, 0, 0xffffffffffff7c00, 0xffffffff7f800000, 0x00   # infinite, NaN, signalling NaN
  row   H2S, 0, 0xfffffffffffffc00, 0xffffffffff800000, 0x00
  row   H2S, 0, 0xfffffffffffffe01, 0xffffffff7fc00000, 0x00
  row   H2S, 0, 0xffffffffffff7dff, 0xffffffff7fc00000, 0x10
  row   H2S, 0, 0xfffffffffffe3c00, 0xffffffff7fc00000, 0x00   # not boxed: bit 16, bit 63, a single, a double
  row   H2S, 0, 0x7fffffffffff3c00, 0xffffffff7fc00000, 0x00
  row   H2S, 0, 0xffffffff3f803c00, 0xffffffff7fc00000, 0x00
  row   H2S, 0, 0x3ff0000000000000, 0xffffffff7fc00000, 0x00
  row   H2D, 0, 0xffffffffffff3c00, 0x3ff0000000000000, 0x00   # 1
  row   H2D, 0, 0xffffffffffff8000, 0x8000000000000000, 0x00   # -0
  row   H2D, 0, 0xffffffffffff7bff, 0x40effc0000000000, 0x00   # the largest number
  row   H2D, 0, 0xffffffffffff8400, 0xbf10000000000000, 0x00   # the smallest normal one
  row   H2D, 0, 0xffffffffffff83ff, 0xbf0ff80000000000, 0x00   # subnormal ones
  row   H2D, 0, 0xffffffffffff0200, 0x3f00000000000000, 0x00
  row   H2D, 0, 0xffffffffffff0001, 0x3e70000000000000, 0x00
  row   H2D, 0, 0xffffffffffff7c00, 0x7ff0000000000000, 0x00   # infinite, NaN, signalling NaN
  row   H2D, 0, 0xfffffffffffffc00, 0xfff0000000000000, 0x00
  row   H2D, 0, 0xfffffffffffffe01, 0x7ff8000000000000, 0x00
  row   H2D, 0, 0xffffffffffff7dff, 0x7ff8000000000000, 0x10
  row   H2D, 0, 0xfffffffffffe3c00, 0x7ff8000000000000, 0x00   # not boxed: bit 16, bit 63, a single, a double
  row   H2D, 0, 0x7fffffffffff3c00, 0x7ff8000000000000, 0x00
  row   H2D, 0, 0xffffffff3f803c00, 0x7ff8000000000000, 0x00
  row   H2D, 0, 0x3ff0000000000000, 0x7ff8000000000000, 0x00
tabend:
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
