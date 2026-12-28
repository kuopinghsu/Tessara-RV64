# A store and two loads become ready in the same cycle, in every order, each of them with or without an exception:
# misaligned address, no memory there, no translation.  First in M mode, then in S mode with address translation.
# With a port of its own for store addresses all three start together, and two exceptions can arrive at once.
# The handler goes on behind the instruction, so every single one has to be reported, with its address, in program order.
  .option norelax
  .option norvc
  .globl _start
  .text
.macro start a, b, c                # the three addresses in the same cycle
  li    a4, 0x111
  li    a5, 0x222
  li    t0, -1
  li    t1, 1
  .rept 5
  div   t0, t0, t1
  .endr
  .balign 32
  addi  t0, t0, 1                   # 0, late
  nop
  nop
  nop
  add   a0, \a, t0
  add   a1, \b, t0
  add   a2, \c, t0
  nop
.endm
.macro finish
  add   s5, s5, a4
  xor   s5, s5, a5
  slli  t1, s5, 13
  xor   s5, s5, t1
  srli  t1, s5, 7
  xor   s5, s5, t1
.endm
_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  srli  t0, t0, 10
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    s0, 0                       # exceptions
  li    s1, 0                       # expected
  li    s5, 1                       # sum of the results
  li    s11, 0                      # pass
pass:
  li    s10, 0                      # what the store and the two loads do, two bits for each
case:
  la    t6, adr
  andi  t2, s10, 3
  srli  t3, s10, 2
  andi  t3, t3, 3
  srli  t4, s10, 4
  sh3add t5, t2, t6
  ld    s2, 0(t5)
  sh3add t5, t3, t6
  ld    s3, 0(t5)
  sh3add t5, t4, t6
  ld    s4, 0(t5)
  snez  t2, t2
  snez  t3, t3
  snez  t4, t4
  add   t2, t2, t3
  add   t2, t2, t4
  sh1add t2, t2, t2                 # three times each
  add   s1, s1, t2
  addi  s3, s3, 8                   # other words than the store; the second load reads what it writes
  .rept 2                           # with a translation from the page tables, and from the TLB
  beqz  s11, 1f
  sfence.vma
1:
  start s2, s3, s4
  sd    s5, 0(a0)
  ld    a4, 0(a1)
  ld    a5, 0(a2)
  finish
  start s2, s3, s4
  ld    a4, 0(a1)
  sd    s5, 0(a0)
  ld    a5, 0(a2)
  finish
  start s2, s3, s4
  ld    a4, 0(a1)
  ld    a5, 0(a2)
  sd    s5, 0(a0)
  finish
  beqz  s11, 2f
  .endr
  andi  t2, s10, 3                  # in this pass everything was done twice
  srli  t3, s10, 2
  andi  t3, t3, 3
  srli  t4, s10, 4
  snez  t2, t2
  snez  t3, t3
  snez  t4, t4
  add   t2, t2, t3
  add   t2, t2, t4
  sh1add t2, t2, t2
  add   s1, s1, t2
2:
  addi  s10, s10, 1
  li    t1, 64
  bne   s10, t1, case
  bnez  s11, 3f
  li    s11, 1                      # the second pass: S mode, memory mapped to itself with a page of 1 GiB
  la    t0, root
  srli  t0, t0, 12
  li    t1, 8
  slli  t1, t1, 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x0800
  csrs  mstatus, t0
  la    t0, pass
  csrw  mepc, t0
  mret
3:
  ecall
  .balign 4
trap:
  csrr  t3, mcause
  li    t4, 9
  beq   t3, t4, end
  csrr  t4, mtval
  csrr  t5, mepc
  addi  t5, t5, 4
  csrw  mepc, t5
  addi  s0, s0, 1
  xor   s5, s5, t4
  add   s5, s5, t3
  mret
end:
  li    gp, 1
  beq   s0, s1, 1f
  li    gp, 3
1:
  la    t0, tohost
  sd    gp, 0(t0)
2: j    2b

  .data
  .balign 4096
root:                               # 0x80000000: memory; 0xc0000000: nothing there; 0x100000000: no translation
  .dword 0, 0, (0x80000000 >> 2) | 0xcf, (0xc0000000 >> 2) | 0xcf
  .zero 4096 - 32
buf:
  .dword 0x0123456789abcdef, 0xfedcba9876543210, 3, 4
  .balign 64
adr:
  .dword buf, buf + 1, 0xc0000100, 0x100000200
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .balign 64
  .globl fromhost
fromhost: .dword 0
