# Every exception that S mode can handle, raised in S and in U mode: the code in scause, the value in stval (the address that failed, in
# the second half of an instruction that of the next page; the instruction itself if it is illegal), the instruction in sepc, the
# state before in sstatus, and the entry: the base of stvec, which only has to be a multiple of 4.  Then the four interrupts of S mode in the
# order of their priority, with one entry for all and with a table.
  .option norelax
  .option norvc
  .option arch, +zicbom, +zicboz
  .globl _start
  .section .text.init, "ax"
  .equ  VS, 0x40000000                 # 18 pages for S mode, see level0
  .equ  VU, 0x40020000                 # the same for U mode
  .equ  UP, 0x80000000                 # the program is there a second time for U mode, this much higher
  .equ  PA, 0x80100000                 # memory of these pages
  .equ  NONE, 0xc0000000               # physical addresses without anything
  .equ  VT, 0x140000000                # addresses whose page table is not in the memory

  .macro expect cause                  # s2, s5: what stval and sepc have to be
  li    s1, \cause
  la    s4, .Lc\@
  li    s3, 0
  .endm
  .macro try cause, op:vararg          # this instruction fails; s2: value of stval
  li    s1, \cause
  la    s4, .Lc\@
  la    s5, .Lt\@
  li    s3, 0
.Lt\@:
  \op
  j     fail
  .balign 4
.Lc\@:
  beqz  s3, fail
  addi  gp, gp, 2
  .endm
  .macro mem cause, at, op:vararg      # ... with the address a5
  li    a5, \at
  add   a5, a5, s11
  mv    s2, a5
  try   \cause, \op
  .endm
  .macro bad op:vararg                 # ... because it is illegal
  la    t0, .Lb\@
  j     .La\@
.Lb\@:
  \op
  .balign 4
.La\@:
  lhu   s2, 0(t0)
  andi  t1, s2, 3
  addi  t1, t1, -3
  bnez  t1, .Ld\@
  lwu   s2, 0(t0)
.Ld\@:
  try   2, \op
  .endm
  .macro go cause, at, epc, tval       # a jump to \at in the pages; the instruction at \epc fails
  li    a5, \at
  add   a5, a5, s11
  li    s5, \epc
  add   s5, s5, s11
  li    s2, \tval
  add   s2, s2, s11
  li    s1, \cause
  la    s4, .Lc\@
  li    s3, 0
  jr    a5
.Lc\@:
  beqz  s3, fail
  addi  gp, gp, 2
  .endm
  .macro to_u spie                     # from S to U mode
  li    t0, 0x120
  csrc  sstatus, t0
  li    t0, \spie << 5
  csrs  sstatus, t0
  la    t0, .Lu\@
  li    t1, UP
  add   t0, t0, t1
  csrw  sepc, t0
  sret
.Lu\@:
  .endm
  .macro to_s                          # and back
  li    s1, 100
  la    s4, .Ls\@
  li    t0, UP
  sub   s4, s4, t0
  ecall
.Ls\@:
  .endm

_start:
  li    gp, 3
  la    t0, mtrap
  csrw  mtvec, t0
  li    t0, (PA + 0x11000) >> 2 | 0x1ff
  csrw  pmpaddr0, t0                   # nobody but M mode may do anything in page 17
  li    t0, -1
  csrw  pmpaddr1, t0
  li    t0, 0x1f18
  csrw  pmpcfg0, t0
  li    t0, 0x02004000                 # mtimecmp: no interrupt of M mode
  li    t1, -1
  sd    t1, 0(t0)
  li    t0, 0xf0
  csrw  menvcfg, t0
  csrw  senvcfg, t0
  li    t0, 0xb3fe & ~(1 << 9)         # an ecall of S mode still goes to M mode
  csrw  medeleg, t0
  li    t0, 0x2222
  csrw  mideleg, t0
  csrw  mie, x0
  csrw  mip, x0
  la    t0, root
  la    t1, level1
  la    t2, level0
  srli  t1, t1, 2
  ori   t1, t1, 1
  sd    t1, 8(t0)
  la    t1, level1
  srli  t2, t2, 2
  ori   t2, t2, 1
  sd    t2, 0(t1)
  srli  t0, t0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  # the first half of an instruction with 32 bits at the end of the pages 8, 10, 12 and 16, one with 16 bits in page 0
  li    t0, PA + 0x8ffe
  li    t1, 0x13
  li    t2, 0x2000
  sh    t1, 0(t0)
  add   t0, t0, t2
  sh    t1, 0(t0)
  add   t0, t0, t2
  sh    t1, 0(t0)
  li    t0, PA + 0x10ffe
  sh    t1, 0(t0)
  li    t0, PA + 0xffe
  li    t1, 1
  sh    t1, 0(t0)
  fence.i
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x6800                     # FS, MPP: S mode
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  la    t0, vec
  csrw  stvec, t0                      # one entry
  li    s8, 2
round:
  csrsi sstatus, 2
  li    s7, 0x120                      # SPP, SPIE of a trap that comes from here
  li    s10, 1
  li    s11, VS
  jal   s0, body
  to_u  1
  li    s7, 0x20
  li    s10, 0
  li    s11, VU
  jal   s0, body
  to_s
  # interrupts: all four are pending.  Nothing comes before they are enabled, then 9, 1, 5 and 13, each of them once
  csrci sstatus, 2
  li    a0, 0x2222
  ecall
  li    s9, 0
  li    t0, 0x2222
  csrw  sie, t0
  .rept 8
  nop
  .endr
  bnez  s9, fail
  li    s7, 0x120
  csrsi sstatus, 2
  jal   s0, seen
  li    t0, 0x2222                     # in U mode they come in any case
  csrci sstatus, 2
  csrw  sie, t0
  li    s9, 0
  li    s7, 0
  to_u  0
  jal   s0, seen
  li    s7, 0x20                       # the ecall in to_s
  to_s
  csrw  sie, x0
  li    a0, 0
  ecall
  addi  gp, gp, 2
  la    t0, vec + 1                    # the second time with a table
  csrw  stvec, t0
  addi  s8, s8, -1
  bnez  s8, round
  # an ecall of S mode for S mode
  li    a0, -1
  ecall
  li    s7, 0x120
  csrsi sstatus, 2
  li    s2, 0
  try   9, ecall

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

seen:                                  # some time for the interrupts
  li    t0, 200
1:
  addi  t0, t0, -1
  bnez  t0, 1b
  li    t0, 0x915d
  bne   s9, t0, fail
  jr    s0

body:
  # fetch: page faults of the first and of the second half, access faults
  go    12, 0x1000, 0x1000, 0x1000     # not valid
  go    12, 0x5004, 0x5004, 0x5004     # A is clear
  go    12, 0x6008, 0x6008, 0x6008     # no X
  go    12, 0xe002, 0xe002, 0xe002     # W without R
  go    12, 0xf000, 0xf000, 0xf000     # a page of the other mode
  go    12, 0x8ffe, 0x8ffe, 0x9000
  go    12, 0xcffe, 0xcffe, 0xd000
  go    12, 0x0ffe, 0x1000, 0x1000     # the 16 bits before are an instruction of their own
  go    1,  0x2000, 0x2000, 0x2000
  go    1,  0x2ffe, 0x2ffe, 0x2ffe
  go    1,  0xaffe, 0xaffe, 0xb000
  go    1,  0x11000, 0x11000, 0x11000  # memory that is protected
  go    1,  0x10ffe, 0x10ffe, 0x11000
  li    a5, VT + 0x1234                # a walk that leaves the memory
  mv    s2, a5
  mv    s5, a5
  li    s1, 1
  la    s4, 1f
  li    s3, 0
  jr    a5
1:
  beqz  s3, fail
  addi  gp, gp, 2
  # misaligned loads and stores
  mem   4, 0x001, lh t0, 0(a5)
  mem   4, 0x07f, lhu t0, 0(a5)
  mem   4, 0x002, lw t0, 0(a5)
  mem   4, 0x003, lwu t0, 0(a5)
  mem   4, 0x004, ld t0, 0(a5)
  mem   4, 0xffd, ld t0, 0(a5)
  mem   4, 0x001, flw f0, 0(a5)
  mem   4, 0x004, fld f0, 0(a5)
  mem   4, 0x002, lr.w t0, (a5)
  mem   4, 0x004, lr.d t0, (a5)
  mem   4, 0x1001, lh t0, 0(a5)        # the address comes before the page
  mem   6, 0x001, sh t0, 0(a5)
  mem   6, 0x002, sw t0, 0(a5)
  mem   6, 0x004, sd t0, 0(a5)
  mem   6, 0xffe, fsw f0, 0(a5)
  mem   6, 0x007, fsd f0, 0(a5)
  mem   6, 0x002, sc.w t0, t0, (a5)
  mem   6, 0x004, sc.d t0, t0, (a5)
  mem   6, 0x001, amoadd.w t0, t0, (a5)
  mem   6, 0x004, amoswap.d t0, t0, (a5)
  # nothing there
  mem   5, 0x2000, lb t0, 0(a5)
  mem   5, 0x2ff8, ld t0, 0(a5)
  mem   5, 0x2008, fld f0, 0(a5)
  mem   5, 0x2010, lr.d t0, (a5)
  mem   7, 0x2003, sb t0, 0(a5)
  mem   7, 0x2ff8, sd t0, 0(a5)
  mem   7, 0x2008, fsd f0, 0(a5)
  mem   7, 0x2010, sc.d t0, t0, (a5)
  mem   7, 0x2014, amoor.w t0, t0, (a5)
  mem   7, 0x2039, cbo.clean 0(a5)
  mem   7, 0x203b, cbo.zero 0(a5)
  mem   5, 0x11008, ld t0, 0(a5)       # memory that is protected
  mem   7, 0x11010, sd t0, 0(a5)
  mem   7, 0x11031, cbo.flush 0(a5)
  li    a5, VT + 0x5678
  mv    s2, a5
  try   5, ld t0, 0(a5)
  try   7, sd t0, 0(a5)
  try   7, amoadd.d t0, t0, (a5)
  # page faults of loads and stores
  mem   13, 0x1000, ld t0, 0(a5)
  mem   13, 0x1fff, lbu t0, 0(a5)
  mem   13, 0x5010, flw f0, 0(a5)
  mem   13, 0x7010, lw t0, 0(a5)       # X only
  mem   13, 0xe010, ld t0, 0(a5)
  mem   13, 0xf010, ld t0, 0(a5)
  mem   13, 0x1008, lr.w t0, (a5)
  mem   15, 0x1000, sd t0, 0(a5)
  mem   15, 0x3009, sb t0, 0(a5)       # read only
  mem   15, 0x4010, sd t0, 0(a5)       # D is clear
  mem   15, 0x5010, sh t0, 0(a5)
  mem   15, 0xe010, sd t0, 0(a5)
  mem   15, 0xf018, fsd f0, 0(a5)
  mem   15, 0x3010, sc.w t0, t0, (a5)
  mem   15, 0x4018, amomax.d t0, t0, (a5)
  mem   15, 0x1023, cbo.zero 0(a5)
  mem   15, 0x3025, cbo.zero 0(a5)
  mem   15, 0x1047, cbo.flush 0(a5)
  # what these pages allow does work
  li    a5, 0x3000
  add   a5, a5, s11
  ld    t0, 0(a5)
  lr.d  t0, (a5)
  cbo.clean (a5)
  li    a5, 0x4000
  add   a5, a5, s11
  ld    t0, 0(a5)
  # illegal instructions
  bad   csrr t0, mstatus
  bad   csrrsi a0, mscratch, 5
  bad   csrrc a0, 0x5c0, a1
  bad   csrw cycle, a7
  bad   mret
  bad   .word 0x02000057               # a vector instruction
  bad   .word 0xfffffffb
  bad   .word 0x00000073 | 31 << 7     # an ecall with a result
  bad   .word 0x02b5d553               # fadd.d with the reserved rounding mode 5
  .option push
  .option rvc
  bad   .half 0
  bad   .half 0x8002                   # c.jr x0
  bad   .half 0x2001                   # c.addiw x0
  bad   .half 0x6101                   # c.addi16sp without a distance
  bad   .half 0x9c79                   # reserved
  .balign 4
  .option pop
  bnez  s10, 1f
  bad   csrr t0, sstatus
  bad   csrrw a7, satp, a6
  bad   sret
  bad   wfi
  bad   sfence.vma x0, a1
1:
  # breakpoints
  la    s2, 1f
  li    s1, 3
  mv    s5, s2
  la    s4, 2f
  li    s3, 0
1:
  ebreak
2:
  beqz  s3, fail
  addi  gp, gp, 2
  la    s2, 1f
  mv    s5, s2
  la    s4, 2f
  li    s3, 0
  .option push
  .option rvc
1:
  c.ebreak
  .option pop
  .balign 4
2:
  beqz  s3, fail
  addi  gp, gp, 2
  bnez  s10, 1f
  li    s2, 0
  try   8, ecall
1:
  jr    s0

  .balign 64
  nop
vec:                                   # at a multiple of 4, not of 8
  .rept 16
  jal   s6, strap
  .endr
strap:
  csrr  t5, scause
  bltz  t5, irq
  csrr  t6, stvec                      # exceptions always come to the first entry
  andi  t6, t6, -4
  addi  t6, t6, 4
  bne   s6, t6, fail
  li    t6, 100
  beq   s1, t6, 1f
  bne   t5, s1, fail
  csrr  t5, stval
  bne   t5, s2, fail
  csrr  t5, sepc
  bne   t5, s5, fail
  csrr  t5, sstatus
  andi  t5, t5, 0x122
  bne   t5, s7, fail
  li    s3, 1
  csrw  sepc, s4                       # goes on in the same mode
  sret
1:
  li    t6, 8
  bne   t5, t6, fail
  li    t6, 0x100
  csrs  sstatus, t6
  csrw  sepc, s4
  sret
irq:
  slli  t5, t5, 1
  srli  t5, t5, 1
  csrr  t6, stvec
  andi  t4, t6, 1
  sub   t6, t6, t4
  addi  t6, t6, 4
  beqz  t4, 1f
  sh2add t6, t5, t6
1:
  bne   s6, t6, fail
  csrr  t6, stval
  bnez  t6, fail
  csrr  t6, sstatus
  andi  t6, t6, 0x122
  bne   t6, s7, fail
  slli  s9, s9, 4
  add   s9, s9, t5
  li    t6, 1
  sll   t6, t6, t5
  csrc  sie, t6
  sret

  .balign 4
mtrap:                                 # only an ecall of S mode: a0 goes to mip; -1: the next ecall is for S mode itself
  csrr  t5, mcause
  li    t6, 9
  bne   t5, t6, fail
  csrr  t5, mepc
  addi  t5, t5, 4
  csrw  mepc, t5
  bltz  a0, 1f
  csrw  mip, a0
  mret
1:
  li    t5, 0xb3fe
  csrw  medeleg, t5
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
root:
  .dword 0xc7, 0, (0x80000000 >> 2) | 0xcf, 0, (0x80000000 >> 2) | 0xdf, (NONE >> 2) | 1
  .zero 4096 - 48
level1:
  .zero 4096
level0:
  .macro pages u
  .set  n, 0
  .irp  f, 0xcf, 0, 0, 0xc3, 0x47, 0x8f, 0xc7, 0xc9, 0xcf, 0, 0xcf, 0, 0xcf, 0x8f, 0xc5, 0
  .if   \f
  .dword ((PA + n * 4096) >> 2) | \f | \u
  .elseif n == 2 || n == 11
  .dword (NONE >> 2) | 0xcf | \u
  .elseif n == 15
  .dword ((PA + n * 4096) >> 2) | 0xcf | (0x10 - \u)
  .else
  .dword 0
  .endif
  .set  n, n + 1
  .endr
  .dword ((PA + 0x10000) >> 2) | 0xcf | \u, ((PA + 0x11000) >> 2) | 0xcf | \u
  .endm
  pages 0
  .zero 112
  pages 0x10
  .zero 4096 - 2 * 144 - 112
