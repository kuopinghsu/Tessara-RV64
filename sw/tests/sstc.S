# The timer of S mode (Sstc): pending exactly as long as time has reached stimecmp, both without a sign; nobody can write that bit while the
# timer is on; the interrupt comes into S mode, from S and from U mode, never too early, and ends a wfi; without the timer the
# bit belongs to M mode.  Lockstep takes pending bits and the time from the core, so the program checks them.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  stimecmp, 0x14d
  .equ  STI, 1 << 5

  .macro mode prv                      # 0 U, 1 S, from M mode
  li    t5, 0x1800
  csrc  mstatus, t5
  li    t5, \prv << 11
  csrs  mstatus, t5
  la    t5, .Lm\@
  csrw  mepc, t5
  mret
.Lm\@:
  .endm
  .macro machine
  ecall
  .endm
  .macro pending csr, val              # after some cycles
  .rept 8
  nop
  .endr
  csrr  t5, \csr
  andi  t5, t5, STI
  li    t6, \val
  bne   t5, t6, fail
  .endm
  .macro next
  addi  gp, gp, 2
  .endm

_start:
  li    gp, 3
  la    t0, mtrap
  csrw  mtvec, t0
  la    t0, strap
  csrw  stvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, 0x02004000                 # mtimecmp: no interrupt of M mode
  li    t1, -1
  sd    t1, 0(t0)
  li    t0, 0x222
  csrw  mideleg, t0
  li    t0, 7
  csrw  mcounteren, t0
  csrw  scounteren, t0
  li    s9, 0                          # interrupts
  # 1: without the timer: stimecmp has no effect, M mode writes the bit, S mode sees it and cannot clear it
  csrw  menvcfg, x0
  csrw  stimecmp, x0
  csrw  mip, x0
  pending mip, 0
  li    t0, STI
  csrs  mip, t0
  mode  1
  pending sip, STI
  csrw  sip, x0
  pending sip, STI
  machine
  csrw  mip, x0
  pending mip, 0
  next
  # 2: with the timer the comparison decides alone: a write to mip or sip changes nothing
  li    t0, 1 << 63
  csrw  menvcfg, t0
  pending mip, STI                     # stimecmp is 0
  csrw  mip, x0
  pending mip, STI
  li    t0, -1
  csrw  stimecmp, t0
  pending mip, 0
  li    t0, STI
  csrs  mip, t0
  pending mip, 0
  mode  1
  pending sip, 0
  csrs  sip, t0
  pending sip, 0
  csrw  stimecmp, x0
  pending sip, STI
  csrw  sip, x0
  pending sip, STI
  next
  # 3: no sign, all 64 bits
  .irp  v, 0x8000000000000000, 0x7fffffffffffffff, 0x100000000, 0xffffffff00000000
  li    t0, \v
  csrw  stimecmp, t0
  pending sip, 0
  .endr
  rdtime t0                            # reached
  csrw  stimecmp, t0
  pending sip, STI
  next
  # 4: the interrupt: only with sie, in S mode only with SIE; not before its time
  li    s10, 1                         # the mode before
  .rept 3
  jal   s0, soon
  li    t0, STI
  csrs  sie, t0
  csrsi sstatus, 2
  jal   s0, wait
  .endr
  csrci sstatus, 2
  li    t0, STI
  csrs  sie, t0
  csrw  stimecmp, x0                   # pending, but not allowed
  .rept 16
  nop
  .endr
  li    t0, 3
  bne   s9, t0, fail
  next
  # 5: wfi with the interrupt switched off in sstatus goes on when the time has come
  .rept 3
  jal   s0, soon
  wfi
  rdtime t0
  csrr  t1, stimecmp
  bltu  t0, t1, fail
  pending sip, STI
  .endr
  next
  # 6: from U mode, where SIE does not matter
  .rept 3
  jal   s0, soon
  li    s10, 0
  machine
  mode  0
  jal   s0, wait
  machine
  mode  1
  .endr
  next
  # 7: the timer goes off with mcounteren.TM too, only its register is out of reach
  machine
  csrw  mcounteren, x0
  li    t0, -1
  csrw  stimecmp, t0
  pending mip, 0
  csrw  stimecmp, x0
  mode  1
  pending sip, STI
  machine

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

soon:                                  # in S mode: the timer to a time that comes soon
  li    t0, STI
  csrs  sie, t0
  rdtime t0
  addi  t0, t0, 4
  csrw  stimecmp, t0
  mv    s8, s9
  jr    s0
wait:                                  # until the interrupt has come
  li    t1, 100000
1:
  bne   s9, s8, 2f
  addi  t1, t1, -1
  bnez  t1, 1b
  j     fail
2:
  jr    s0

  .balign 4
strap:
  csrr  t3, scause
  li    t4, (1 << 63) | 5
  bne   t3, t4, fail
  rdtime t3
  csrr  t4, stimecmp
  bltu  t3, t4, fail
  csrr  t3, sstatus
  srli  t3, t3, 8
  andi  t3, t3, 1
  bne   t3, s10, fail
  addi  s9, s9, 1
  li    t3, -1                         # and it is gone
  csrw  stimecmp, t3
  pending sip, 0
  sret

  .balign 4
mtrap:                                 # an ecall: on in M mode
  csrr  t5, mcause
  addi  t5, t5, -8
  sltiu t5, t5, 2
  beqz  t5, fail
  csrr  t5, mepc
  addi  t5, t5, 4
  csrw  mepc, t5
  li    t5, 0x1800
  csrs  mstatus, t5
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
