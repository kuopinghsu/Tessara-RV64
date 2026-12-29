# Event counters (Zihpm) with overflow interrupt and mode filters (Sscofpmf, Smcntrpmf): what the counters count, mcountinhibit, reads
# from the lower modes, the overflow with its interrupt in M and in S mode, scountovf, writes of all the registers.  For the default
# number of counters, 8.  What each event counts is in pmu.S.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  LCOFI, 1 << 13
  .equ  OF, 1 << 63
  .equ  MINH, 1 << 62
  .equ  SINH, 1 << 61
  .equ  UINH, 1 << 60

  .macro mode prv                      # 0 U, 1 S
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
  li    s1, 0
  la    s4, .Lm\@
  ecall
.Lm\@:
  .endm
  .macro want csr, val                 # changes only t5 and t6
  csrr  t5, \csr
  li    t6, \val
  bne   t5, t6, fail
  .endm
  .macro ill op:vararg
  li    s1, 2
  li    s3, 0
  la    s4, .Li\@
  \op
  j     fail
.Li\@:
  beqz  s3, fail
  .endm
  .macro settle n=60                   # until everything before has been counted and an interrupt has come: 60 passes, at least as
  fence                                # many cycles
  li    a7, \n                         # the handler leaves a7 alone
.Ls\@:
  addi  a7, a7, -1
  bnez  a7, .Ls\@
  .endm
  .macro next
  addi  gp, gp, 2
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  csrw  stvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, -1
  csrw  mcounteren, t0
  csrw  scounteren, t0
  li    s6, 2
again:
  # 1: registers: which bits they have; counters 11 and up are zero
  li    t0, -1
  .irp  n, 3,4,5,6,7,8,9,10
  csrw  mhpmevent\n, t0
  want  mhpmevent\n, 0xf00000000000007f
  .endr
  csrw  mhpmevent11, t0
  want  mhpmevent11, 0
  csrw  mhpmevent31, t0
  want  mhpmevent31, 0
  csrw  mhpmcounter11, t0
  want  mhpmcounter11, 0
  csrw  mcountinhibit, t0
  want  mcountinhibit, 0x7fd
  .irp  n, 3,4,5,6,7,8,9,10
  csrw  mhpmcounter\n, t0
  want  mhpmcounter\n, -1
  want  hpmcounter\n, -1
  .endr
  .irp  n, 0x321, 0x322                # mcyclecfg, minstretcfg
  csrw  \n, t0
  want  \n, MINH | SINH | UINH
  csrw  \n, x0
  want  \n, 0
  .endr
  want  0xda0, 0x7f8                   # scountovf: OF of all
  csrw  mcounteren, x0
  want  0xda0, 0x7f8                   # M mode sees all of it
  mode  1
  want  0xda0, 0
  machine
  li    t0, 0x28
  csrw  mcounteren, t0
  mode  1
  want  0xda0, 0x28
  ill   csrw 0xda0, x0
  csrr  t0, hpmcounter3
  ill   csrr t0, hpmcounter4
  machine
  mode  0
  ill   csrr t0, 0xda0
  csrr  t0, hpmcounter5
  ill   csrr t0, hpmcounter6
  machine
  li    t0, -1
  csrw  mcounteren, t0
  .irp  n, 3,4,5,6,7,8,9,10
  csrw  mhpmevent\n, x0
  csrw  mhpmcounter\n, x0
  .endr
  want  0xda0, 0
  next
  # 2: mcountinhibit: cycle and instret stand still, then go on
  csrr  t2, mcycle
  csrr  t3, minstret
  .rept 8
  nop
  .endr
  csrr  t0, mcycle
  bne   t0, t2, fail
  csrr  t0, minstret
  bne   t0, t3, fail
  csrw  mcountinhibit, x0
  csrr  t3, minstret
  .rept 8
  nop
  .endr
  csrr  t4, minstret
  sub   t4, t4, t3
  li    t0, 9
  bne   t4, t0, fail
  next
  # cycle and instret with the filters: they count in the modes whose bit is clear.  Counter 3 has event 1 and the same filter as cycle,
  # counter 4 event 2 and that of instret; both pairs show the same, but for what comes later
  .macro cfilt bits, in, out           # in: a mode in which they count, out: one in which they stand still
  csrw  mcountinhibit, t2              # t2: all bits
  li    t0, \bits
  csrw  0x321, t0
  csrw  0x322, t0
  li    t0, \bits | 1
  csrw  mhpmevent3, t0
  li    t0, \bits | 2
  csrw  mhpmevent4, t0
  csrw  mhpmcounter3, x0
  csrw  mhpmcounter4, x0
  csrw  mcycle, x0
  csrw  minstret, x0
  csrw  mcountinhibit, x0
  .if   \out != 3
  mode  \out
  .endif
  csrr  s8, cycle
  csrr  s9, instret
  settle
  csrr  t0, cycle
  csrr  t1, instret
  bne   t0, s8, fail
  bne   t1, s9, fail
  .if   \out != 3
  machine
  .endif
  .if   \in != 3
  mode  \in
  .endif
  csrr  s8, cycle
  csrr  s9, instret
  settle
  csrr  t0, cycle
  csrr  t1, instret
  sub   t0, t0, s8
  sub   t1, t1, s9
  li    t3, 60                         # 121 of settle, 1 for li, 2 csrr
  bltu  t0, t3, fail
  addi  t1, t1, -124
  bnez  t1, fail
  .if   \in != 3
  machine
  .endif
  csrw  mcountinhibit, t2
  settle
  csrr  t0, mcycle
  csrr  t1, mhpmcounter3
  sub   t1, t1, t0
  addi  t1, t1, 4
  sltiu t1, t1, 9
  beqz  t1, fail
  csrr  t0, minstret
  csrr  t1, mhpmcounter4
  sub   t1, t1, t0
  addi  t1, t1, 4
  sltiu t1, t1, 9
  beqz  t1, fail
  .endm
  li    t2, -1
  cfilt MINH, 1, 3
  cfilt SINH, 3, 1
  cfilt UINH, 1, 0
  cfilt MINH | SINH, 0, 1
  csrw  0x321, x0
  csrw  0x322, x0
  csrw  mhpmevent3, x0
  csrw  mhpmevent4, x0
  next
  # 3: a loop of 100 passes: instructions, branches, loads, stores.  What is counted a few cycles late is waited for.
  li    t0, 0x7d
  csrw  mcountinhibit, t0
  li    t0, 2
  csrw  mhpmevent3, t0                 # instructions
  li    t0, 3
  csrw  mhpmevent4, t0                 # branches
  li    t0, 8
  csrw  mhpmevent5, t0                 # loads
  li    t0, 9
  csrw  mhpmevent6, t0                 # stores
  .irp  n, 3,4,5,6
  csrw  mhpmcounter\n, x0
  .endr
  la    a0, data
  li    t0, 100
  csrw  mcountinhibit, x0
1:
  ld    t1, 0(a0)
  lw    t2, 8(a0)
  sd    t1, 16(a0)
  addi  t0, t0, -1
  bnez  t0, 1b
  settle
  li    t0, 0x7d
  csrw  mcountinhibit, t0
  want  mhpmcounter5, 200
  want  mhpmcounter6, 100
  csrr  t0, mhpmcounter3               # 500, 122 of settle, li, and both csrw or not
  addi  t0, t0, -623
  sltiu t0, t0, 3
  beqz  t0, fail
  csrr  t0, mhpmcounter4               # 100 and 60, some more on a wrong path
  addi  t0, t0, -160
  sltiu t0, t0, 60
  beqz  t0, fail
  next
  # 4: cycles, page walks, misses of the data cache, mispredicted branches
  li    t0, 1
  csrw  mhpmevent3, t0
  li    t0, 6
  csrw  mhpmevent4, t0
  li    t0, 4
  csrw  mhpmevent5, t0
  li    t0, 12
  csrw  mhpmevent6, t0                 # traps
  .irp  n, 3,4,5,6
  csrw  mhpmcounter\n, x0
  .endr
  csrw  mcountinhibit, x0
  csrr  s8, mcycle
  srli  t1, s8, 63                     # zero.  The addresses need it, so that no load starts before the counters count:
  li    a0, 0x80400000                 # a line that comes too early is not counted, and with enough ways it stays
  add   a0, a0, t1
  li    t0, 64
  li    t2, 3 * 4096                   # not a stream
1:
  ld    t1, 0(a0)
  add   a0, a0, t2
  add   t3, t3, t1
  addi  t0, t0, -1
  bnez  t0, 1b
  fence
  ill   csrw 0xda0, x0
  ill   csrw 0xda0, x0
  csrr  s9, mcycle
  csrr  t0, mhpmcounter3
  sub   s9, s9, s8
  sub   t0, t0, s9                     # between 0 and some cycles more
  bltz  t0, fail
  sltiu t0, t0, 60
  beqz  t0, fail
  csrr  t0, mhpmcounter4               # 64, some more on a wrong path
  sltiu t1, t0, 64
  bnez  t1, fail
  sltiu t1, t0, 80
  beqz  t1, fail
  csrr  t0, mhpmcounter5
  beqz  t0, fail                       # at least the end of the loop
  want  mhpmcounter6, 2
  next
  # 5: filters: a loop in every mode, with each of the three bits
  .macro filt bits, m, s, u            # does it count in M, S, U mode?
  li    t0, \bits | 9                  # stores
  csrw  mhpmevent3, t0
  csrw  mhpmcounter3, x0
  jal   ra, stores
  want  mhpmcounter3, \m * 50
  csrw  mhpmcounter3, x0
  mode  1
  jal   ra, stores
  machine
  want  mhpmcounter3, \s * 50
  csrw  mhpmcounter3, x0
  mode  0
  jal   ra, stores
  machine
  want  mhpmcounter3, \u * 50
  .endm
  filt  0, 1, 1, 1
  filt  MINH, 0, 1, 1
  filt  SINH, 1, 0, 1
  filt  UINH, 1, 1, 0
  filt  MINH | SINH | UINH, 0, 0, 0
  next
  # 6: overflow: sets OF and the interrupt once; with OF set no more interrupts
  csrw  mie, x0
  csrw  mip, x0
  li    t0, 9
  csrw  mhpmevent4, t0
  li    t0, -50
  csrw  mhpmcounter4, t0
  jal   ra, stores
  want  mhpmcounter4, 0
  want  mhpmevent4, OF | 9
  want  0xda0, 0x10
  csrr  t0, mip
  li    t1, LCOFI
  and   t0, t0, t1
  beqz  t0, fail
  csrc  mip, t1
  csrr  t0, mip
  and   t0, t0, t1
  bnez  t0, fail
  li    t0, -20
  csrw  mhpmcounter4, t0
  jal   ra, stores
  want  mhpmcounter4, 30
  csrr  t0, mip
  and   t0, t0, t1
  bnez  t0, fail
  next
  # one before the overflow there is none
  li    t0, 9
  csrw  mhpmevent4, t0
  li    t0, -51
  csrw  mhpmcounter4, t0
  jal   ra, stores
  want  mhpmcounter4, -1
  want  mhpmevent4, 9
  next
  # the overflow comes at every moment around a write of mhpmevent.  With OF set until then: before the write nothing is left of
  # it, behind the write there are OF and the interrupt.  Counter 5 counts cycles; it starts s5 below zero
  li    t1, LCOFI
  li    t2, OF | 1
  li    t3, 1
  li    s5, 1
1:
  csrw  mhpmevent5, t2
  csrc  mip, t1
  neg   t0, s5
  csrw  mhpmcounter5, t0
  csrw  mhpmevent5, t3
  settle 120                           # the counter needs up to 99 cycles
  csrr  t0, mhpmevent5
  srli  t0, t0, 63
  csrr  t4, mip
  and   t4, t4, t1
  snez  t4, t4
  bne   t0, t4, fail
  li    t4, 1
  bne   s5, t4, 2f
  bnez  t0, fail                       # the first one is before the write
2:
  addi  s5, s5, 1
  li    t4, 100
  bne   s5, t4, 1b
  beqz  t0, fail                       # the last one is behind it
  next
  # with OF clear and an instruction that sets another bit of the register, OF and the interrupt are always there
  li    t4, UINH
  li    s5, 1
1:
  csrw  mhpmevent5, t3
  csrc  mip, t1
  neg   t0, s5
  csrw  mhpmcounter5, t0
  csrs  mhpmevent5, t4
  settle 120
  want  mhpmevent5, OF | UINH | 1
  csrr  t0, mip
  and   t0, t0, t1
  beqz  t0, fail
  addi  s5, s5, 1
  li    t0, 100
  bne   s5, t0, 1b
  csrw  mhpmevent5, x0
  csrc  mip, t1
  next
  # 7: the interrupt in M mode
  li    s1, OF | 13
  li    s3, 0
  li    t0, LCOFI
  csrw  mie, t0
  csrsi mstatus, 8
  la    a0, data
  sd    x0, 0(a0)                      # the store that overflows the counter
  settle
  csrci mstatus, 8
  li    t0, 1
  bne   s3, t0, fail
  want  mhpmevent4, OF | 9
  next
  # 8: delegated to S mode, which reads scountovf and clears sip; it does not count in M mode
  li    t0, LCOFI
  csrw  mideleg, t0
  want  mideleg, LCOFI
  li    t0, MINH | 9
  csrw  mhpmevent4, t0
  li    t0, -10
  csrw  mhpmcounter4, t0
  jal   ra, stores
  li    s1, OF | 13
  li    s3, 0
  mode  1
  want  sie, LCOFI
  csrsi sstatus, 2
  jal   ra, stores
  settle
  csrci sstatus, 2
  li    t0, 1
  bne   s3, t0, fail
  want  sip, 0
  want  0xda0, 0x10
  want  hpmcounter4, 40
  li    t0, LCOFI                      # S mode can also set it
  csrs  sip, t0
  want  sip, LCOFI
  csrc  sip, t0
  csrw  sie, x0
  machine
  csrw  mideleg, x0
  csrw  mie, x0
  want  scause, OF | 13
  csrw  scause, x0
  next
  addi  s6, s6, -1
  bnez  s6, again

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 64
stores:                                # 50 stores, then all of them have been counted
  li    t0, 50
  la    a0, data
1:
  sd    t0, 32(a0)
  addi  t0, t0, -1
  bnez  t0, 1b
  settle
  ret

  .balign 4
trap:                                  # s1: 0: any ecall, back to M mode at s4; 2: illegal instruction, on at s4; else an interrupt
  bltz  s1, irq
  csrr  t5, mcause
  beqz  s1, 1f
  bne   t5, s1, fail
  li    s3, 1
  csrw  mepc, s4                       # stays in its mode
  mret
1:
  li    t6, 8
  bltu  t5, t6, fail
  li    t5, 0x1800
  csrs  mstatus, t5
  csrw  mepc, s4
  mret
irq:
  li    t5, LCOFI
  csrr  a5, 0xda0                      # both modes may read it
  li    a6, 0x10
  bne   a5, a6, fail
  csrc  sip, t5                        # in M mode it is not delegated: no effect
  addi  s3, s3, 1
                                       # which mode?  scause is set only by the interrupt of S mode
  csrr  a5, scause
  beq   a5, s1, smode_irq
  csrr  a5, mcause
  bne   a5, s1, fail
  csrc  mip, t5
  csrr  a5, mip
  and   a5, a5, t5
  bnez  a5, fail
  mret
smode_irq:
  csrr  a5, sip
  and   a5, a5, t5
  bnez  a5, fail
  sret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 64
data:   .dword 1, 2, 3, 4, 5, 6, 7, 8
