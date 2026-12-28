# Zkt: the time that an instruction needs for its result does not depend on the values in its registers.
#   All instructions of the list in the specification that the core has and that read a register, and the two of Zicond.
#   Each of them runs in a chain, where every one waits for the result of the one before.  The chain has to take the same number
#   of cycles for all pairs of values.  With -DDIV the first instruction is divu: then the test has to fail.
  .option norelax
  .option arch, +zicond
  .globl _start
  .data 1
table:                            # addresses of the functions, then a zero
  .section .text.init, "ax"

  .macro unit body:vararg         # a function for one instruction: values in a0 and a1, result: cycles in s6
  .balign 64
f\@:
  .pushsection .data, 1
  .dword f\@
  .popsection
  divu  s2, s3, s4                # meanwhile the front end fills its buffers, so every run starts in the same state
  divu  s2, s2, s4
  csrr  s5, cycle
  xor   s2, s5, s5                # the values are there after the first count and not before: the core works out of order
  add   a0, a0, s2
  add   a1, a1, s2
  \body
  csrr  s6, cycle
  sub   s6, s6, s5
  ret
  .endm

  .macro rr op                    # two registers
  mv    t0, a0
  .rept 16
  \op   t1, t0, a1
  \op   t0, a0, t1
  .endr
  .endm

  .macro ri op, i, j              # a register and a constant; xor brings new values into the chain
  mv    t0, a0
  .rept 8
  \op   t1, t0, \i
  xor   t1, t1, a1
  \op   t0, t1, \j
  xor   t0, t0, a0
  .endr
  .endm

  .macro r1 op                    # one register
  mv    t0, a0
  .rept 8
  \op   t1, t0
  xor   t1, t1, a1
  \op   t0, t1
  xor   t0, t0, a0
  .endr
  .endm

  .macro cr op                    # compressed: the first operand is also the result
  mv    a2, a0
  mv    a3, a1
  .rept 8
  \op   a2, a3
  c.xor a2, a1
  \op   a3, a2
  c.xor a3, a0
  .endr
  .endm

  .macro ci op, i:vararg          # compressed: a register and a constant, or only a register
  mv    a2, a0
  .rept 8
  \op   a2 \i
  c.xor a2, a1
  \op   a2 \i
  c.xor a2, a0
  .endr
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    s3, -1
  li    s4, 3
  la    s0, table
  li    s1, 0                     # number of the instruction
1:
  ld    s7, 0(s0)
  beqz  s7, 5f
  addi  s0, s0, 8
  addi  s1, s1, 1
  la    s8, values
  la    s9, values_end
  li    s10, 0                    # cycles with the first pair
  ld    a0, 0(s8)
  ld    a1, 8(s8)
  jalr  s7                        # these fill the caches and train the branch predictor
  jalr  s7
2:
  li    s11, 1000
  .rept 4                         # the shortest one of four runs counts: what the core did before can cost a cycle
  ld    a0, 0(s8)
  ld    a1, 8(s8)
  jalr  s7
  bgeu  s6, s11, 3f
  mv    s11, s6
3:
  .endr
  bnez  s10, 4f
  mv    s10, s11
4:
  bne   s10, s11, fail
  addi  s8, s8, 16
  bne   s8, s9, 2b
  j     1b
5:
  li    a0, 1
  j     out
trap:
  li    s1, 0
fail:                             # number of the instruction in the table; 0: a trap
  slli  a0, s1, 1
  addi  a0, a0, 3
out:
  la    t0, tohost
6:
  sd    a0, 0(t0)
  j     6b

  .option norvc
#ifdef DIV
  unit  rr divu
#endif
  .irp  op, add, sub, sll, slt, sltu, xor, srl, sra, or, and, addw, subw, sllw, srlw, sraw
  unit  rr \op
  .endr
  .irp  op, addi, slti, sltiu, xori, ori, andi, addiw
  unit  ri \op, 1, -2048
  .endr
  .irp  op, slli, srli, srai, rori
  unit  ri \op, 1, 63
  .endr
  .irp  op, slliw, srliw, sraiw, roriw
  unit  ri \op, 1, 31
  .endr
  .irp  op, mul, mulh, mulhsu, mulhu, mulw
  unit  rr \op
  .endr
  .irp  op, ror, rol, rorw, rolw, andn, orn, xnor, czero.eqz, czero.nez
  unit  rr \op
  .endr
  .irp  op, rev8, zext.h          # zext.h is packw with x0
  unit  r1 \op
  .endr
  .option rvc
  .option arch, +zcb
  .irp  op, c.sub, c.xor, c.or, c.and, c.subw, c.addw, c.add, c.mv, c.mul
  unit  cr \op
  .endr
  .irp  op, c.addi, c.addiw, c.andi
  unit  ci \op, , -7
  .endr
  .irp  op, c.srli, c.srai, c.slli
  unit  ci \op, , 35
  .endr
  .irp  op, c.not, c.zext.b
  unit  ci \op
  .endr

  .data 1
  .dword 0
  .data 0
  .balign 64
values:
  .dword 0, 0,  0, -1,  -1, 0,  -1, -1,  1, -1
  .dword 1 << 63, -1,  1 << 63, 1,  (1 << 63) - 1, 2
  .dword 0xffffffff, 0x80000000,  0x8000000080000000, 0x3f
  .dword 0x5555555555555555, 0xaaaaaaaaaaaaaaaa,  0x0123456789abcdef, 0xfedcba9876543210,  0x9e3779b97f4a7c15, 0xd1b54a32d192ed03
values_end:
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .balign 64
  .globl fromhost
fromhost: .dword 0
