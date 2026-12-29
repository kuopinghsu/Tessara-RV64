# The registers that RVB23 asks for, seen by the program itself: who the core is, the width of the lower modes, what menvcfg and senvcfg
# can hold, which addresses and modes stvec takes and which ones satp does not, the delegation, the pending bits that S mode may
# write, and which counters and which timer the lower modes may read.  The lockstep comparison takes counters and pending
# interrupts from the core, so they are checked here.  Traps into S mode are in strap.S, event counters in hpm.S, the timer in sstc.S.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  UXL64, 2 << 32
  .equ  PMM, 3 << 32                   # menvcfg and senvcfg: pointer masking, an option of the profile that may be there or not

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
  .macro put csr, val, get             # written \val, read \get
  li    t5, \val
  csrw  \csr, t5
  want  \csr, \get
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
  .macro next
  addi  gp, gp, 2
  .endm

_start:
  li    gp, 3
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, 0x02004000                 # mtimecmp: no interrupt of M mode
  li    t1, -1
  sd    t1, 0(t0)
  fence
  # 1: no vendor, one hart with number 0, no configuration structure; extensions A B C D F I M S U, which cannot be switched off
  want  mvendorid, 0
  want  marchid, 0
  want  mimpid, 0
  want  mhartid, 0
  want  0xf15, 0
  want  misa, 0x800000000014112f
  put   misa, 0, 0x800000000014112f
  next
  # 2: S and U mode have 64 bits and are little-endian, and that is fixed
  li    t0, 0xf << 32
  csrc  mstatus, t0
  csrr  t1, mstatus
  and   t1, t1, t0
  li    t2, 0xa << 32
  bne   t1, t2, fail
  csrs  mstatus, t0
  csrr  t1, mstatus
  and   t1, t1, t0
  bne   t1, t2, fail
  put   sstatus, 0, UXL64
  put   sstatus, -1, UXL64 | (1 << 63) | 0xc6122      # SD; MXR, SUM, FS, SPP, SPIE, SIE; no VS, XS, UBE
  put   sstatus, 0x6000, UXL64 | (1 << 63) | 0x6000
  put   sstatus, 0x2000, UXL64 | 0x2000               # the FPU has nothing to be saved
  next
  # 3: menvcfg and senvcfg: stimecmp, memory types and cache-block operations; the A and D bits are never set by the core (Svade)
  .macro env csr, val, get
  li    t5, \val
  csrw  \csr, t5
  csrr  t5, \csr
  li    t6, ~PMM
  and   t5, t5, t6
  li    t6, \get
  bne   t5, t6, fail
  .endm
  env   menvcfg, -1, (3 << 62) | 0xf1
  env   menvcfg, 0, 0
  env   menvcfg, 0x20, 0               # an invalidate of the reserved kind 2: not allowed
  env   menvcfg, 1 << 61, 0            # ADUE
  env   senvcfg, -1, 0xf1
  env   senvcfg, 0x10, 0x10
  env   senvcfg, 0, 0
  next
  # 4: stvec holds every address with a distance of 4 bytes, for one entry and for a table
  .irp  a, 0x80000004, 0x3ffffffffc, 0xffffffc000000000, 0xfffffffffffffffc, 0x80000100, 0
  put   stvec, \a, \a
  put   stvec, \a | 1, \a | 1
  .endr
  li    t0, 0x80000206                 # 2 is no mode: one of the others
  csrw  stvec, t0
  csrr  t0, stvec
  andi  t0, t0, 2
  bnez  t0, fail
  next
  # 5: satp: Sv39 with all 16 bits of an address space, all 44 bits of the root; a write with another mode does nothing at all
  put   satp, (8 << 60) | (0xffff << 44) | 0xfffffffffff, (8 << 60) | (0xffff << 44) | 0xfffffffffff
  put   satp, (8 << 60) | (0x5aa5 << 44) | 0x80123, (8 << 60) | (0x5aa5 << 44) | 0x80123
  .irp  m, 1,2,3,4,5,6,7,9,10,11,12,13,14,15
  put   satp, (\m << 60) | (0x1234 << 44) | 0x456, (8 << 60) | (0x5aa5 << 44) | 0x80123
  .endr
  put   satp, 0, 0
  next
  # 6: S mode can handle every exception that the core can raise there or in U mode, and its four interrupts
  put   medeleg, -1, 0xb3fe
  put   mideleg, -1, 0x2222
  put   sie, -1, 0x2222
  put   sie, 0, 0
  csrw  medeleg, x0
  # sip: software and counter overflow can be written, timer and external are set by M mode only
  put   menvcfg, 0, 0
  put   mip, 0, 0
  put   sip, -1, 0x2002
  put   sip, 0, 0
  li    t0, 0x220
  csrw  mip, t0
  want  sip, 0x220
  put   sip, 0, 0x220
  put   mip, 0, 0
  csrw  mideleg, x0                    # what M mode keeps for itself is not visible
  li    t0, 0x2222
  csrw  mie, t0
  csrw  mip, t0
  want  sie, 0
  want  sip, 0
  csrw  mie, x0
  csrw  mip, x0
  next
  # 7: scause holds every code from 0 to 63 with and without the bit of an interrupt, sepc every even address, stval everything
  li    t0, 63
  li    t2, 1 << 63
1:
  csrw  scause, t0
  csrr  t1, scause
  bne   t1, t0, fail
  or    t3, t0, t2
  csrw  scause, t3
  csrr  t1, scause
  bne   t1, t3, fail
  addi  t0, t0, -1
  bgez  t0, 1b
  put   sepc, -1, -2
  put   sepc, 0x3ffffffffe, 0x3ffffffffe
  put   sepc, 0xffffffc000000002, 0xffffffc000000002
  put   stval, 0x123456789abcdef1, 0x123456789abcdef1
  put   stval, -1, -1
  put   sscratch, -1, -1
  next
  # 8: counters: 32 bits in each of the two registers.  A bit in s8 for each counter that traps; those that do not exist read as zero
  la    s6, cases
  la    s7, cases_end
2:
  ld    s10, 0(s6)                     # mcounteren
  ld    s11, 8(s6)                     # scounteren
  csrw  mcounteren, s10
  csrw  scounteren, s11
  csrr  t0, mcounteren
  bne   t0, s10, fail
  csrr  t0, scounteren
  bne   t0, s11, fail
  li    s1, -1
  jal   s5, counters
  bnez  s8, fail                       # M mode reads all of them
  mode  1
  li    s1, -1
  jal   s5, counters
  machine
  li    t0, 0xffffffff
  xor   t1, s10, t0
  bne   s8, t1, fail
  mode  0
  li    s1, -1
  jal   s5, counters
  machine
  li    t0, 0xffffffff
  and   t1, s10, s11
  xor   t1, t1, t0
  bne   s8, t1, fail
  addi  s6, s6, 16
  bne   s6, s7, 2b
  # nobody writes them there, and the lower modes do not see the registers of M mode
  li    t0, -1
  csrw  mcounteren, t0
  csrw  scounteren, t0
  mode  1
  ill   csrw cycle, x0
  ill   csrw hpmcounter3, x0
  ill   csrr t0, mcycle
  ill   csrr t0, mhpmcounter3
  ill   csrr t0, mhpmevent3
  ill   csrr t0, mcounteren
  machine
  next
  # 9: stimecmp: S mode needs menvcfg.STCE and mcounteren.TM, U mode never gets it
  .macro timer tm, stce
  li    t0, \tm << 1
  csrw  mcounteren, t0
  li    t0, \stce << 63
  csrw  menvcfg, t0
  li    t0, 0x123456789abcdef0
  csrw  0x14d, t0
  want  0x14d, 0x123456789abcdef0
  mode  1
  .if   \tm & \stce
  li    t0, -1
  csrw  0x14d, t0
  want  0x14d, -1
  .else
  ill   csrr t0, 0x14d
  ill   csrw 0x14d, x0
  .endif
  machine
  mode  0
  ill   csrr t0, 0x14d
  ill   csrw 0x14d, x0
  machine
  .endm
  timer 0, 0
  timer 0, 1
  timer 1, 0
  timer 1, 1
  next
  # 10: registers of extensions that are not there, and those of 32-bit cores: illegal in every mode
  .irp  c, 0x008, 0x009, 0x00a, 0x00f, 0x011, 0x015, 0x017, 0x10c, 0x10d, 0x150, 0x151, 0x15c, 0x181, 0x200, 0x204, 0x280, 0x30c, 0x5c0, 0x600, 0x7b0, 0xb80, 0xc20, 0xc21, 0xc22, 0xc80, 0xc82, 0xdb0
  ill   csrr t0, \c
  mode  1
  ill   csrr t0, \c
  machine
  .endr

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 64
counters:
  li    s8, 0
  li    s9, 0
  csrr  t0, cycle
  csrr  t0, time
  csrr  t0, instret
  .irp  n, 3,4,5,6,7,8,9,10
  csrr  t0, hpmcounter\n
  .endr
  li    t0, 0
  .irp  n, 11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  csrr  t0, hpmcounter\n
  or    s9, s9, t0
  .endr
  bnez  s9, fail
  jr    s5

  .balign 4
trap:                                  # s1: 0: any ecall, back to M mode at s4; 2: illegal instruction, on at s4; -1: a counter, on behind it
  bltz  s1, 2f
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
2:
  csrr  t5, mcause
  li    t6, 2
  bne   t5, t6, fail
  csrr  t5, mtval                      # the instruction: csrr t0, 0xc00 + n
  li    t6, 0xc00022f3
  sub   t5, t5, t6
  srli  t6, t5, 20
  sltiu t5, t6, 32
  beqz  t5, fail
  li    t5, 1
  sll   t5, t5, t6
  or    s8, s8, t5
  csrr  t5, mepc
  addi  t5, t5, 4
  csrw  mepc, t5
  mret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 8
cases:
  .dword 0, 0,  0xffffffff, 0,  0, 0xffffffff,  0xffffffff, 0xffffffff
  .dword 0x55555555, 0x33333333,  0xaaaaaaaa, 0x0f0f0f0f,  0x0f0f0f0f, 0xcccccccc,  0xffff0000, 0x00ffff00
  .dword 1, 7,  2, 7,  4, 7,  7, 1,  7, 2,  7, 4,  0x7f8, 0x558
cases_end:
