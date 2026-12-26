# Addresses that do not exist because of their upper bits: loads on every port, stores, atomic instructions, jumps, returns from
# traps and trap vectors must fault, and must never arrive at the address that is left when these bits are cut off.
# In M mode without translation and in S mode with Sv39.  Found by a review: no other program uses such addresses.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"

# expect a trap: x31 is where to go on, s7 counts the traps
  .macro next label
  la    s11, \label
  .endm
# a wrong path ends here
  .macro never
  li    s1, 200
  j     fail
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  la    t1, root                        # one page of 1 GiB: 0x80000000 at the same address
  li    t0, (0x80000000 >> 12 << 10) | 0xcf
  sd    t0, 16(t1)
  li    t0, 0x6000
  csrs  mstatus, t0
  li    s7, 0
  li    s8, 0                           # traps expected
  li    s9, 0                           # 0: M mode, 1: S mode
  li    s1, 1
  jal   s0, body
  li    s1, 10
  bne   s7, s8, fail

  la    t1, root
  srli  t1, t1, 12
  li    t0, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  li    t0, 1 << 3                      # ebreak to S mode
  csrw  medeleg, t0
  li    t0, 1 << 1                      # and its software interrupt
  csrw  mideleg, t0
  li    s9, 1
  li    s1, 2
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x0800
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  jal   s0, body
  li    s1, 11
  bne   s7, s8, fail
  li    a0, 1
  j     exit
fail:
  slli  a0, s1, 1
  ori   a0, a0, 1
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

body:
  la    s2, masks
  la    s3, masks_end
loop:
  ld    s4, 0(s2)
  la    a0, data
  xor   a1, a0, s4                      # the address that does not exist
  # loads: the bad one second, first, both; several sizes
  .irp  op, ld, lw, lbu, lh
  next  1f
  mv    t5, a0
  mv    t6, a1
  .p2align 4
  \op   a2, 0(t5)
  \op   a3, 8(t6)
  add   a4, a3, a2
  never
1:
  next  1f
  mv    t5, a0
  mv    t6, a1
  .p2align 4
  \op   a2, 16(t6)
  \op   a3, 8(t5)
  never
1:
  next  1f
  mv    t5, a1
  mv    t6, a1
  .p2align 4
  nop
  \op   a2, 0(t5)
  \op   a3, 8(t6)
  never
1:
  .endr
  addi  s8, s8, 12
  next  1f
  fld   fa0, 0(a0)
  fld   fa1, 0(a1)
  never
1:
  next  1f
  fsd   fa0, 0(a1)
  never
1:
  next  1f
  sd    s4, 0(a1)
  never
1:
  next  1f
  sb    s4, 0(a0)
  sb    s4, 1(a1)
  never
1:
  next  1f
  amoadd.d a2, s4, (a1)
  never
1:
  next  1f
  lr.w  a2, (a1)
  never
1:
  next  1f
  la    t0, target
  xor   t0, t0, s4
  jalr  ra, 0(t0)
  never
1:
  addi  s8, s8, 7
  # return from a trap
  next  1f
  la    t0, target
  xor   t0, t0, s4
  bnez  s9, 2f
  csrw  mepc, t0
  csrr  t1, mepc
  li    t1, 0x1800
  csrs  mstatus, t1
  mret
2:
  csrw  sepc, t0
  csrr  t1, sepc
  li    t1, 0x100
  csrs  sstatus, t1
  sret
  .p2align 2
1:
  addi  s8, s8, 1
  beqz  s9, 9f
  # trap vector: direct, then an interrupt with a vector (mtvec would never get out of it again, but uses the same logic)
  next  1f
  la    t0, target
  xor   t0, t0, s4
  csrw  stvec, t0
  csrr  t1, stvec
  ebreak
  never
1:
  next  1f
  la    t0, target
  xor   t0, t0, s4
  ori   t0, t0, 1
  csrw  stvec, t0
  li    t0, 2
  csrw  sie, t0
  csrw  sip, t0
  csrsi sstatus, 2
  nop
  nop
  nop
  never
1:
  csrw  sip, x0
  addi  s8, s8, 2
9:
  addi  s2, s2, 8
  bne   s2, s3, loop
  jr    s0

  .p2align 6
target:                                 # where all of them arrive if the upper bits get lost
  .rept 16
  j     lost
  .endr
lost:
  li    s1, 201
  j     fail

  .p2align 2
trap:
  addi  s7, s7, 1
  csrr  s10, mcause
  csrr  t3, mepc
  csrr  t4, mtval
  csrr  t3, mstatus
  li    t3, 2                           # an illegal instruction is an error of this program
  beq   s10, t3, 1f
  csrw  mepc, s11
  mret
1:
  li    s1, 202
  li    t0, 0x1800
  csrs  mstatus, t0
  la    t0, fail
  csrw  mepc, t0
  mret

  .data
  .p2align 6
data:
  .fill 16, 8, 0x3ff0000000000000
masks:
  .irp  b, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63
  .dword 1 << \b
  .endr
  .dword 0xffffff8000000000, 0x7fffffc000000000, 0xffffff4000000000, 0xfffffe8000000000, 0xfffffec000000000, 0x5555558000000000
  .dword 0xaaaaaa8000000000, 0x0000010000000000, 0x000001c000000000, 0x8000004000000000, 0x7fffff8000000000, 0x00000fc000000000
  .dword 0xfeffffc000000000, 0x1234564000000000
masks_end:
  .p2align 12
root:
  .fill 512, 8, 0
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
