# Address spaces of Sv39: satp changes all the time, without a fence.  Eight spaces map the same addresses to pages of their own, with data
# and with code.  Their numbers differ in one of the 16 bits or in many, so the TLBs hold entries of all of them side by side.
# Every load, store and fetch has to meet the page of its space, also after a time without translation; one page belongs to all (G).
# Then what has an effect at once: SUM and MXR in sstatus, MPRV in mstatus.  Fences with every kind of operands, for the present
# space and for another one.
# With -DOWN also entries that become valid, or allow more, without any fence.  An access may still meet the old entry then, but after a page fault or
# two it has to work.  Spike never takes these faults, so this part checks itself.
  .option norelax
  .option norvc
  .option arch, +zicbom
  .globl _start
  .section .text.init, "ax"
  .equ  ROUNDS, 500
  .equ  VA, 0x40000000                 # the same in every space: pages 0 to 3 data, 4 code, 5 of U mode, from 16 on empty
  .equ  VG, 0x40200000                 # a page of all spaces
  .equ  DATA, 0x80140000               # pages of space n: DATA + n * 0x8000.  Not at 0x80100000, where the simulator answers with bus errors when -DOWN runs
  .equ  TABS, 0x80180000               # tables of space n: TABS + n * 0x4000, for the levels 2, 1 and 0
  .equ  TABG, 0x801a0000               # table of level 0 for the common page
  .equ  PAGEG, 0x801a1000
  .equ  MORE, 0x80200000               # pages for the empty entries

  .macro try cause, op:vararg          # this has to fail
  li    s6, \cause
  la    s4, .Lt\@
  li    s5, 0
  \op
  j     fail
.Lt\@:
  beqz  s5, fail
  .endm
  .macro next
  addi  gp, gp, 2
  .endm
  .macro space n                       # changes t0
  ld    t0, \n * 8(s2)
  csrw  satp, t0
  .endm
  .macro is reg, n, page               # the mark of a page; changes t0
  li    t0, \n * 16 + \page + 0x100
  bne   \reg, t0, fail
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
  li    t0, 0xb000                     # page faults go to S mode
  csrw  medeleg, t0
  li    t0, 0xf0
  csrw  menvcfg, t0
  csrw  mcounteren, t0
  li    t0, 72                         # event: page table walks for loads and stores
  csrw  mhpmevent4, t0
  # the pages and the tables
  la    s2, satps
  la    a5, asids
  li    s3, 0
1:
  slli  a0, s3, 14
  li    t0, TABS
  add   a0, a0, t0                     # level 2
  li    t0, 0x1000
  add   a1, a0, t0                     # level 1
  add   a2, a1, t0                     # level 0
  slli  a3, s3, 15
  li    t0, DATA
  add   a3, a3, t0                     # pages
  srli  t1, a1, 2
  ori   t1, t1, 1
  sd    t1, 8(a0)
  li    t1, (0x80000000 >> 2) | 0xef   # the program and all tables, common to all spaces
  sd    t1, 16(a0)
  srli  t1, a2, 2
  ori   t1, t1, 1
  sd    t1, 0(a1)
  li    t1, (TABG >> 2) | 1
  sd    t1, 8(a1)
  la    a4, kinds
  li    t2, 0
2:
  slli  t3, t2, 12
  add   t3, t3, a3                     # page t2: its entry and its mark
  srli  t4, t3, 2
  add   t5, a4, t2
  lbu   t5, 0(t5)
  or    t4, t4, t5
  sh3add t5, t2, a2
  sd    t4, 0(t5)
  slli  t4, s3, 4
  add   t4, t4, t2
  addi  t4, t4, 0x100
  sd    t4, 0(t3)
  addi  t2, t2, 1
  li    t4, 6
  bne   t2, t4, 2b
  li    t3, 0x4000                     # page 4: li a0, n; ret
  add   t3, t3, a3
  slli  t4, s3, 20
  li    t5, 0x00008067 << 32 | 0x513
  or    t4, t4, t5
  sd    t4, 0(t3)
  lhu   t1, 0(a5)                      # satp
  slli  t1, t1, 44
  srli  t2, a0, 12
  or    t1, t1, t2
  li    t2, 8 << 60
  or    t1, t1, t2
  sd    t1, 0(s2)
  addi  a5, a5, 2
  addi  s2, s2, 8
  addi  s3, s3, 1
  li    t1, 8
  bne   s3, t1, 1b
  li    t0, TABG
  li    t1, (PAGEG >> 2) | 0xe7
  sd    t1, 0(t0)
  la    s2, satps
  space 0
  sfence.vma
  fence.i
  li    t0, 0x1000
  csrc  mstatus, t0
  li    t0, 0x800
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  # 1: any space after any other
  li    s0, 0x9e3779b9
  li    s1, ROUNDS
2:
  li    t0, 0x5851f42d4c957f2d
  mul   s0, s0, t0
  addi  s0, s0, 0x3d
  srli  a0, s0, 40
  andi  s3, a0, 7                      # the space
  sh3add t0, s3, s2
  ld    s9, 0(t0)
  srli  a1, a0, 3
  andi  a1, a1, 3                      # the page
  slli  a2, a1, 12
  li    t0, VA
  add   a2, a2, t0
  slli  s7, s3, 4                      # its mark
  add   s7, s7, a1
  addi  s7, s7, 0x100
  srli  a3, a0, 5
  andi  a3, a3, 1
  li    a4, VA + 0x4000
  csrw  satp, s9
  bnez  a3, 3f                         # the fetch comes first or last
  jalr  a4
  bne   a0, s3, fail
3:
  ld    t1, 0(a2)
  bne   t1, s7, fail
  ld    t1, 8(a2)                      # each page counts its visits
  addi  t1, t1, 1
  sd    t1, 8(a2)
  li    t0, VG
  ld    t1, 0(t0)
  addi  t1, t1, 1
  sd    t1, 0(t0)
  beqz  a3, 4f
  jalr  a4
  bne   a0, s3, fail
4:
  srli  t0, s0, 50
  andi  t0, t0, 3
  bnez  t0, 5f
  csrw  satp, x0                       # without translation, and back
  slli  t1, s3, 15
  li    t0, DATA
  add   t1, t1, t0
  slli  t0, a1, 12
  add   t1, t1, t0
  ld    t1, 0(t1)
  bne   t1, s7, fail
  csrw  satp, s9
  ld    t1, 0(a2)
  bne   t1, s7, fail
5:
  addi  s1, s1, -1
  bnez  s1, 2b
  li    t0, VG
  ld    t1, 0(t0)
  li    t2, ROUNDS
  bne   t1, t2, fail
  li    t0, DATA                       # all visits together
  li    t1, 64
  li    t2, 0
  li    t4, 0x1000
6:
  andi  t3, t1, 7                      # pages 0 to 3 of each space
  addi  t3, t3, -1
  andi  t3, t3, 4
  beqz  t3, 7f
  ld    t3, 8(t0)
  add   t2, t2, t3
7:
  add   t0, t0, t4
  addi  t1, t1, -1
  bnez  t1, 6b
  li    t1, ROUNDS
  bne   t1, t2, fail
  next
  # 2: SUM and MXR work at once, in both directions, with the translation in the TLB
  space 6
  li    a2, VA + 0x5000
  li    a3, VA + 0x4000
  li    a4, 1 << 18
  li    a5, 1 << 19
  .rept 3
  try   13, ld t1, 0(a2)
  try   15, sd t1, 8(a2)
  csrs  sstatus, a4
  ld    t1, 0(a2)
  is    t1, 6, 5
  sd    t1, 8(a2)
  csrc  sstatus, a4
  try   13, ld t1, 0(a2)
  try   13, ld t1, 0(a3)
  csrs  sstatus, a5
  lwu   t1, 0(a3)
  li    t2, 6 << 20 | 0x513
  bne   t1, t2, fail
  try   15, sd t1, 0(a3)               # MXR is for loads only
  csrc  sstatus, a5
  try   13, ld t1, 0(a3)
  .endr
  next
  # 3: MPRV: M mode uses the space of satp, or none
  ecall
  li    t1, 0x800                      # MPP: S mode
  csrs  mstatus, t1
  li    a4, 1 << 17
  .irp  n, 1, 7, 2, 4
  space \n
  li    a2, VA + 0x3000
  li    a3, DATA + \n * 0x8000 + 0x3000
  csrs  mstatus, a4
  ld    t1, 0(a2)
  csrc  mstatus, a4
  is    t1, \n, 3
  ld    t1, 0(a3)
  is    t1, \n, 3
  .endr
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  next
  # 4: the pages 0 and 1 of a space change places; behind a fence that concerns them the new entries count
  .macro swap n, a, b                  # entry of page \a for page \b and the other way round
  li    a0, TABS + \n * 0x4000 + 0x2000
  li    t1, ((DATA + \n * 0x8000 + \a * 0x1000) >> 2) | 0xc7
  li    t2, ((DATA + \n * 0x8000 + \b * 0x1000) >> 2) | 0xc7
  sd    t1, 0(a0)
  sd    t2, 8(a0)
  .endm
  .macro look n, a, b
  li    a2, VA
  li    a3, VA + 0x1000
  ld    t1, 0(a2)
  ld    t2, 0(a3)
  is    t1, \n, \a
  is    t2, \n, \b
  .endm
  lhu   s7, asids + 6                  # the number of space 3
  space 3
  look  3, 0, 1
  swap  3, 1, 0
  sfence.vma
  look  3, 1, 0
  swap  3, 0, 1
  sfence.vma x0, s7
  look  3, 0, 1
  swap  3, 1, 0
  sfence.vma a2
  sfence.vma a3
  look  3, 1, 0
  swap  3, 0, 1
  sfence.vma a2, s7
  sfence.vma a3, s7
  look  3, 0, 1
  # the same from another space
  .macro far a, b, op1, op2:vararg
  space 5
  look  5, 0, 1
  swap  3, \a, \b
  \op1
  \op2
  look  5, 0, 1
  space 3
  look  3, \a, \b
  .endm
  .macro all
  sfence.vma
  .endm
  .macro its
  sfence.vma x0, s7
  .endm
  .macro both
  sfence.vma a2, s7
  sfence.vma a3, s7
  .endm
  far   1, 0, all
  far   0, 1, its
  far   1, 0, both
  far   0, 1, its
  next
#ifdef OWN
  # 5: an empty entry gets a page without a fence, in the handler of the page fault: the access works after one fault, at most three.  In
  # the same way a page that is clean, or that nobody has used, gets its D and A bits
  space 1
  li    s8, TABS + 0x4000 + 0x2000     # its table of level 0
  li    s4, 0
  li    s10, VA + 0x10000
  li    s11, (MORE >> 2) | 0xc7
  li    s1, 16
1:
  mv    s7, s11                        # the handler puts it into the entry
  li    s5, 0
  ld    t1, 0(s10)
  bnez  t1, fail
  jal   s6, once
  mv    s7, s11                        # valid already, no fault
  li    s5, 0
  sd    s10, 0(s10)
  ld    t1, 0(s10)
  bne   t1, s10, fail
  bnez  s5, fail
  li    t0, 0x1000
  add   s10, s10, t0
  addi  s11, s11, 0x400
  # the first access is a store
  mv    s7, s11
  li    s5, 0
  sd    s11, 8(s10)
  jal   s6, once
  ld    t1, 8(s10)
  bne   t1, s11, fail
  li    t0, 0x1000
  add   s10, s10, t0
  addi  s11, s11, 0x400
  # an entry without D: a load needs no fault, an atomic instruction does
  srli  t2, s10, 12
  andi  t2, t2, 511
  sh3add t2, t2, s8
  addi  s7, s11, -0x80
  sd    s7, 0(t2)
  li    s5, 0
  ld    t1, 0(s10)
  jal   s6, few
  mv    s7, s11
  li    s5, 0
  li    t1, 5
  amoadd.d t1, t1, 0(s10)
  jal   s6, once
  ld    t1, 0(s10)
  li    t2, 5
  bne   t1, t2, fail
  li    t0, 0x1000
  add   s10, s10, t0
  addi  s11, s11, 0x400
  # a fetch, first with A clear
  li    t0, 0x00008067
  slli  t1, s11, 2                     # its page, through the common addresses
  li    t2, ~4095
  and   t1, t1, t2
  sw    t0, 0(t1)
  fence.i
  srli  t2, s10, 12
  andi  t2, t2, 511
  sh3add t2, t2, s8
  addi  t1, s11, 0xb - 0xc7            # X, R, V
  sd    t1, 0(t2)
  addi  s7, s11, 0x4b - 0xc7           # ... and A
  li    s5, 0
  jalr  s10
  jal   s6, once
  li    t0, 0x1000
  add   s10, s10, t0
  addi  s11, s11, 0x400
  addi  s1, s1, -1
  bnez  s1, 1b
  next
  # 6: a wrong path meets the empty entry: its jump waits for a word that is not in the cache, and nobody has seen it before, so the core goes on
  # behind it (no branch: the predictor calls some taken that it has never seen).  The entry becomes valid long after that, and the access comes long
  # after that again.  The fault of the wrong path may still be there, but it counts only once
  .macro wrong op:vararg
  la    t0, slow
  cbo.flush (t0)
  fence
  ld    t1, 0(t0)                      # 0
  la    t2, .Lw\@
  add   t2, t2, t1
  jr    t2
  \op
  fence
.Lw\@:
  .endm
  .macro pause n
  li    t0, \n
.Lp\@:
  mul   t1, t0, t0
  addi  t0, t0, -1
  bnez  t0, .Lp\@
  .endm
  .macro late n, op1, op2              # wrong path and access, both to the page s10
  li    s7, 0
  li    s5, 0
  wrong \op1
  pause \n
  bnez  s5, fail                       # a wrong path never traps
  srli  t2, s10, 12
  andi  t2, t2, 511
  sh3add t2, t2, s8
  sd    s11, 0(t2)
  fence
  pause \n
  \op2
  li    t0, 1
  bltu  t0, s5, fail
  li    t0, 0x1000
  add   s10, s10, t0
  addi  s11, s11, 0x400
  .endm
  li    s7, 0
  csrr  s3, hpmcounter4
  .irp  n, 1, 50, 700
  late  \n, "ld t1, 0(s10)", "ld t1, 0(s10)"
  bnez  t1, fail
  late  \n, "sd x0, 0(s10)", "sd s10, 8(s10)"
  late  \n, "ld t1, 0(s10)", "amoadd.d t1, s10, (s10)"
  bnez  t1, fail
  late  \n, "amoadd.d t1, t1, (s10)", "sd s10, 8(s10)"
  .endr
  csrr  t0, hpmcounter4                # page walks: one for each of the 12 accesses, and one for each wrong path that has really looked for its page
  sub   t0, t0, s3
  li    t1, 20
  bltu  t0, t1, fail
#endif

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

once:                                  # s5: number of faults
  beqz  s5, fail
few:
  li    t0, 3
  bgtu  s5, t0, fail
  jr    s6

  .balign 4
strap:                                 # s4: where it goes on after a fault that has to come; 0: the access is tried again, and the entry becomes s7 before, if not 0
  addi  s5, s5, 1
  beqz  s4, 1f
  csrr  t5, scause
  bne   t5, s6, fail
  csrw  sepc, s4
  sret
1:
  beqz  s7, 2f
  csrr  t5, stval
  li    t6, VA
  sub   t5, t5, t6
  srli  t5, t5, 12
  sh3add t5, t5, s8
  sd    s7, 0(t5)
2:
  sret

  .balign 4
mtrap:                                 # an ecall: on in M mode
  csrr  t5, mcause
  addi  t5, t5, -9
  bnez  t5, fail
  csrr  t5, mepc
  addi  t5, t5, 4
  csrw  mepc, t5
  li    t5, 0x1800
  csrs  mstatus, t5
  mret

  .balign 8
asids:
  .half 0, 1, 0x8000, 0x8001, 0x0100, 0x5555, 0xaaaa, 0xffff
kinds:
  .byte 0xc7, 0xc7, 0xc7, 0xc7, 0x49, 0xd7

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 8
satps:
  .zero 64
  .balign 64
slow:
  .zero 64
