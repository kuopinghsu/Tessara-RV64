# Pointer masking (Smmpm, Smnpm, Ssnpm): the upper 7 or 16 bits of a data address are ignored, as PMM of mseccfg, menvcfg or senvcfg says
# for the mode whose rights an access has.
# 1. the fields PMM of the three registers
# 2. every kind of access in every mode, with and without translation and MPRV, with all three lengths, MXR on and off, pointers with
#    tags of all kinds to pages that exist, that do not, that are read-only, that the PMP closes, that have no memory: the result, the
#    cause and the address in mtval or stval, and that nothing arrives at the address that is left when the upper bits are cut off
# 3. stores and loads of one place with different tags: forwarding, parts of it, a store that knows its address late, atomic
#    instructions, cbo.zero; many pages and lines that are not in the TLB and the cache
# 4. another setting between two loads; a load as the first instruction after a change of the mode
# 5. what is not masked: fetches, the addresses in page table entries, the operand of sfence.vma; and tagged addresses of devices
# The exit code says where it has failed: the number of the check, or for part 2 (context, MXR, PMM, page, operation), see "bad".
  .option norelax
  .option norvc
  .option arch, +zicbom, +zicboz, +zicbop, +zfhmin
  .globl _start
  .section .text.init, "ax"

  .equ  P, 0x80400000                   # physical pages of this test, outside of the program
  .equ  VL, 0x40000000                  # they are here in the lower half of the virtual addresses
  .equ  VH, 0xffffffffc0000000          # and here in the upper half
  .equ  ALIAS, 0x40000000               # U mode runs the program at its address plus this
  .equ  D0, 0x8182838485868788          # what the memory has before an operation
  .equ  D1, 0x1122334455667799          # what a store writes
  .equ  MARK, 0x5a5a                    # a2 if the operation writes no register
  .equ  OPS, 30
  .equ  ENV, 0xd0                       # menvcfg, senvcfg: cache operations are allowed, cbo.inval writes back
  .equ  MPRV, 1 << 17
  .equ  SUM, 1 << 18
  .equ  MXR, 1 << 19
  .equ  FS, 0x2000
  .equ  MPP_S, 0x800

  .macro check a, b                     # the two registers have to be equal
  addi  gp, gp, 1
  bne   \a, \b, fail
  .endm
  .macro set csr, v:vararg
  li    t0, \v
  csrw  \csr, t0
  .endm
  .macro pmm m, s, u                    # PMM of the three modes
  set   mseccfg, \m << 32
  set   menvcfg, (\s << 32) | ENV
  set   senvcfg, (\u << 32) | ENV
  .endm
  .macro mode mpp, alias=0              # go on in mode \mpp: 0 U, 1 S.  \alias: 1 for U mode with translation
  li    t0, (\mpp << 11) | FS | SUM
  csrw  mstatus, t0
  la    t0, .Lmode\@
  li    t1, \alias * ALIAS
  add   t0, t0, t1
  csrw  mepc, t0
  mret
.Lmode\@:
  .endm
  .macro to_user                        # S mode: sret to the instruction behind it, in U mode with translation
  la    t0, .Luser\@
  li    t1, ALIAS
  add   t0, t0, t1
  csrw  sepc, t0
  li    t0, 0x100
  csrc  sstatus, t0
  sret
.Luser\@:
  .endm
  .macro machine                        # back in M mode
  la    s4, .Lmachine\@
  ecall
.Lmachine\@:
  la    s4, trapped                     # nothing may trap here
  .endm
  .macro expect cause, tval             # in M mode: the trap that has just come back
  addi  gp, gp, 1
  li    t0, \cause
  bne   s11, t0, fail
  bne   s10, \tval, fail
  .endm
  .macro traps cause, tval, insn:vararg # \insn has this trap, behind it the program is in M mode
  la    s4, .Ltraps\@
  \insn
  j     fail
.Ltraps\@:
  expect \cause, \tval
  la    s4, trapped
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  la    s4, trapped
  li    gp, 1
  # physical memory: page 3 is closed for all modes, all the rest is open
  set   pmpaddr0, ((P + 0x3000) >> 2) | 0x1ff
  set   pmpaddr1, -1
  set   pmpcfg0, 0x1f98
  li    t0, FS
  csrs  mstatus, t0
  # page tables: 1 GiB pages for the program, one for S mode at its address, one for U mode
  la    s0, root
  li    t0, (0x80000000 >> 2) | 0xcf
  sd    t0, 16(s0)
  li    t0, (0x80000000 >> 2) | 0xdf
  sd    t0, 24(s0)
  la    t1, level1
  srli  t0, t1, 2
  ori   t0, t0, 1
  sd    t0, 8(s0)
  li    t2, 511 * 8
  add   t2, t2, s0
  sd    t0, 0(t2)
  la    t2, level0
  srli  t0, t2, 2
  ori   t0, t0, 1
  sd    t0, 0(t1)
  # 4 KiB pages, for U mode and with SUM for S mode: 0 and 16 to 511 are normal, 1 does not exist
  li    t0, (P >> 2) | 0xd7
  li    t3, 0
1:
  sd    t0, 0(t2)
  addi  t0, t0, 1 << 10
  addi  t2, t2, 8
  addi  t3, t3, 1
  li    t4, 512
  bne   t3, t4, 1b
  la    t2, level0
  sd    x0, 8(t2)
  li    t0, ((P + 0x2000) >> 2) | 0xd3  # 2: read-only.  3: closed by the PMP
  sd    t0, 16(t2)
  li    t0, (0xff00000000 >> 2) | 0xd7  # 4: no memory
  sd    t0, 32(t2)
  li    t0, ((P + (1 << 48)) >> 2) | 0xd7  # 5: a physical address that would be right without its upper bits
  sd    t0, 40(t2)
  li    t0, (0x02004000 >> 2) | 0xd7    # 6: a device, the timer
  sd    t0, 48(t2)
  la    t0, strap
  csrw  stvec, t0

  # ------------------------------------------------------------ 1. the registers
  .macro field csr, others              # \others: bits that can be set in addition when all ones are written
  .irp  v, 0, 2, 3
  set   \csr, \v << 32
  csrr  t1, \csr
  check t1, t0
  .endr
  li    t0, 1 << 32                     # 3 without its lower bit is 2
  csrrc t1, \csr, t0
  csrr  t1, \csr
  slli  t2, t0, 1
  check t1, t2
  csrrs t1, \csr, t0                    # and with it 3
  csrr  t1, \csr
  or    t2, t2, t0
  check t1, t2
  slli  t0, t0, 1
  csrrc t1, \csr, t0                    # 1 is reserved and becomes 0
  csrr  t1, \csr
  check t1, x0
  set   \csr, 1 << 32
  csrr  t1, \csr
  check t1, x0
  set   \csr, -1
  csrr  t1, \csr
  li    t0, (3 << 32) | \others
  and   t1, t1, t0
  check t1, t0
  set   \csr, ~(3 << 32)
  csrr  t1, \csr
  li    t0, 3 << 32
  and   t1, t1, t0
  check t1, x0
  csrw  \csr, x0
  .endm
  csrr  t1, mseccfg                     # after reset
  check t1, x0
  field mseccfg, 0
  field menvcfg, 0xd1
  field senvcfg, 0xd1
  set   mseccfg, -1                     # nothing else is in this register
  csrr  t1, mseccfg
  li    t0, 3 << 32
  check t1, t0
  csrw  mseccfg, x0
  la    s4, 1f                          # the upper half of a core with 32 bits does not exist
  csrr  t1, 0x757
  j     fail
1:
  la    s4, trapped
  li    t0, 2
  check s11, t0
  mode  1
  la    s4, 1f
  csrr  t1, mseccfg                     # only for M mode
  j     fail
1:
  la    s4, trapped
  li    t0, 2
  check s11, t0

  # ------------------------------------------------------------ 2. every access in every mode
  # s0 context, s1 MXR, s2 number of the length, s3 page, s5 operations left for it, s6 operation, s7 random number
  .macro rnd
  slli  t0, s7, 13
  xor   s7, s7, t0
  srli  t0, s7, 7
  xor   s7, s7, t0
  slli  t0, s7, 17
  xor   s7, s7, t0
  .endm
  la    s0, contexts
  li    s6, 0
  li    s7, 0x1234567890abcdef
context:
  li    t0, 0
  lbu   t1, 2(s0)
  beqz  t1, 1f
  la    t0, root
  srli  t0, t0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
1:
  csrw  satp, t0
  sfence.vma
  li    t0, 0xa0f0                      # traps of loads and stores go to S mode
  lbu   t1, 3(s0)
  neg   t1, t1
  and   t0, t0, t1
  csrw  medeleg, t0
  li    s1, 0
with_mxr:
  li    s2, 0
length:
  # the register of this access gets the length s2, the others get the other two
  addi  t2, s2, 1
  addi  t3, s2, 2
  li    t4, 3
  bltu  t2, t4, 1f
  addi  t2, t2, -3
1:
  bltu  t3, t4, 1f
  addi  t3, t3, -3
1:
  rnd
  bltz  s7, 1f                          # which of the others gets which one
  mv    t0, t2
  mv    t2, t3
  mv    t3, t0
1:
  .irp  r, t2, t3
  snez  t0, \r                          # number 0, 1, 2: PMM 0, 2, 3
  add   \r, \r, t0
  slli  \r, \r, 32
  .endr
  snez  t0, s2
  add   t4, s2, t0
  slli  t4, t4, 32
  lbu   t5, 5(s0)
  li    t0, 3
  beq   t5, t0, 2f
  beqz  t5, 1f
  mv    t0, t3                          # S: menvcfg
  mv    t3, t4
  mv    t4, t0
  j     2f
1:
  mv    t0, t2                          # U: senvcfg
  mv    t2, t4
  mv    t4, t0
2:
  csrw  mseccfg, t4
  ori   t3, t3, ENV
  csrw  menvcfg, t3
  ori   t2, t2, ENV
  csrw  senvcfg, t2
  la    s3, vpages
  lbu   t0, 2(s0)
  beqz  t0, 1f
  lbu   t0, 5(s0)
  li    t1, 3
  bne   t0, t1, 2f
1:
  la    s3, ppages
2:
page:
  lbu   s5, 19(s3)
  beqz  s1, operation                   # with MXR a part of them
  addi  s5, s5, 3
  srli  s5, s5, 2
operation:
  rnd
  addi  s6, s6, 1
  li    t0, OPS
  bne   s6, t0, 1f
  li    s6, 0
1:
  # a4: the address without a tag, s8: the memory behind it
  ld    a4, 0(s3)
  ld    s8, 8(s3)
  srli  t0, s7, 20
  andi  t0, t0, 0x3f8
  add   a4, a4, t0
  add   s8, s8, t0
  la    t2, op_info
  add   t2, t2, s6
  lbu   t2, 0(t2)                       # 1:0 size, 3:2 kind: 0 load, 1 store, 2 cache operation, 3 prefetch; 4: any address
  srli  t0, t2, 4
  srli  t3, t2, 2
  andi  t3, t3, 3
  andi  t2, t2, 3
  li    s9, 0                           # cause of the trap, 0 for none
  beqz  t0, 1f
  srli  t0, s7, 40
  andi  t0, t0, 7
  add   a4, a4, t0
  j     2f
1:
  lbu   t0, 18(s3)
  beqz  t0, 2f
  li    t0, 1                           # not aligned: half of the size, so never for bytes
  sll   t0, t0, t2
  srli  t0, t0, 1
  beqz  t0, 2f
  add   a4, a4, t0
  li    s9, 4
  slli  t0, t3, 1
  add   s9, s9, t0
2:
  # t5: number of bits that are ignored, t6: the tags that are possible then
  lbu   t5, 5(s0)
  addi  t5, t5, -3
  snez  t5, t5
  and   t5, t5, s1                      # MXR counts below M mode
  addi  t5, t5, -1
  li    t0, 7
  mul   t0, t0, s2
  srli  t1, s2, 1
  slli  t1, t1, 1
  add   t0, t0, t1                      # 0, 7, 16
  and   t5, t5, t0
  li    t6, -1
  li    t0, 64
  sub   t0, t0, t5
  sll   t6, t6, t0
  bnez  t5, 1f
  li    t6, 0
1:
  # a0: the address with a tag, on pages that exist most often a possible one
  la    t0, tags
  srli  t1, s7, 50
  andi  t1, t1, 30
  add   t0, t0, t1
  lhu   t0, 0(t0)
  slli  t0, t0, 48
  lbu   t1, 16(s3)
  bnez  t1, 1f
  srli  t1, s7, 58
  andi  t1, t1, 3
  beqz  t1, 1f
  and   t0, t0, t6
1:
  xor   a0, a4, t0
  # a3: another way to the memory with another tag, for lr
  lbu   t0, 2(s0)
  lbu   t1, 5(s0)
  li    a3, P
  beqz  t0, 1f
  li    t0, 3
  beq   t1, t0, 1f
  li    a3, VH
1:
  li    t0, P
  sub   t0, s8, t0
  add   a3, a3, t0
  slli  t0, s7, 5
  and   t0, t0, t6
  xor   a3, a3, t0
  # a5: the address after the masking
  sll   a5, a0, t5
  lbu   t0, 2(s0)
  lbu   t1, 5(s0)
  beqz  t0, 1f
  li    t0, 3
  beq   t1, t0, 1f
  sra   a5, a5, t5
  li    t4, 13
  j     2f
1:
  srl   a5, a5, t5
  li    t4, 5
2:
  # the trap: not aligned, no such address, or what the page gives
  bnez  s9, 3f
  snez  t0, t3
  slli  t0, t0, 1
  add   t4, t4, t0
  mv    s9, t4
  bne   a5, a4, 3f
  lbu   s9, 16(s3)
  beqz  t3, 3f
  lbu   t0, 17(s3)
  li    t1, 1
  beq   t3, t1, 1f
  beqz  s9, 3f                          # cache operations need one of the two rights
1:
  mv    s9, t0
3:
  li    t0, 3
  bne   t3, t0, 1f
  li    s9, 0                           # a prefetch never has a trap
1:
  # memory and registers before it
  li    t0, D0
  sd    t0, 0(s8)
  li    t0, 2
  bne   t3, t0, 1f
  cbo.clean (s8)                        # cbo.inval in M mode throws the line away
1:
  li    a1, D1
  fmv.d.x fa1, a1
  li    a2, MARK
  li    a6, -1
  la    t1, ops
  slli  t0, s6, 4
  add   t1, t1, t0
  jal   ra, run
  # the cause and the address
  li    t0, -1
  beq   a6, t0, 1f
  mv    s11, a6                         # seen by S mode
  mv    s10, a7
1:
  li    t3, MARK
  li    t4, D0
  beqz  s9, 1f
  li    gp, 1
  bne   s11, s9, bad
  li    gp, 2
  bne   s10, a5, bad
  j     2f
1:
  lbu   t0, 0(s0)                       # none: the ecall behind it
  addi  t0, t0, 8
  li    gp, 1
  bne   s11, t0, bad
  la    t0, results
  slli  t1, s6, 4
  add   t0, t0, t1
  ld    t3, 0(t0)
  ld    t4, 8(t0)
2:
  li    gp, 3
  bne   a2, t3, bad
  li    gp, 4
  ld    t0, 0(s8)
  bne   t0, t4, bad

  addi  s5, s5, -1
  bnez  s5, operation
  addi  s3, s3, 24
  ld    t0, 0(s3)
  bnez  t0, page
  addi  s2, s2, 1
  li    t0, 3
  bne   s2, t0, length
  addi  s1, s1, 1
  li    t0, 2
  bne   s1, t0, with_mxr
  addi  s0, s0, 8
  lbu   t0, 0(s0)
  li    t1, 0xff
  bne   t0, t1, context
  li    s1, 0
  csrw  medeleg, x0

  # ------------------------------------------------------------ 3. one place, several tags
  # a0, a3, a4: three pointers to it; the same with pointers to an array of 64 pages
  .macro three s, base, t1, t2, t3      # in the context \s; \t1 to \t3 change the upper bits
  li    a0, (\base) ^ (\t1 << 48)
  li    a3, (\base) ^ (\t2 << 48)
  li    a4, (\base) ^ (\t3 << 48)
  la    s0, \s
  la    t1, places
  jal   ra, run
  addi  gp, gp, 1
  bnez  a2, fail
  li    a0, ((\base) + 0x10000) ^ (\t2 << 48)
  li    a3, ((\base) + 0x10000) ^ (\t3 << 48)
  la    t1, pages
  jal   ra, run
  addi  gp, gp, 1
  bnez  a2, fail
  sfence.vma
  .endm
  .macro translate on
  .if   \on
  la    t0, root
  srli  t0, t0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  .else
  csrw  satp, x0
  .endif
  sfence.vma
  .endm
  li    gp, 0x1000
  translate 0
  pmm   3, 0, 0
  three c_m, P, 0xffff, 0x1234, 0
  pmm   2, 0, 0
  three c_m, P, 0xfe00, 0x0200, 0
  pmm   0, 3, 0
  three c_sb, P, 0x8000, 0x7fff, 0
  pmm   0, 0, 2
  three c_ub, P, 0x5400, 0xaa00, 0
  translate 1
  pmm   0, 3, 2
  three c_s, VL, 0xffff, 0x0001, 0
  three c_s, VH, 0x8000, 0, 0x7fff
  three c_u, VL, 0xfe00, 0, 0x8000
  three c_ms, VH, 0x4321, 0xffff, 0
  pmm   3, 2, 3
  three c_s, VH, 0xfe00, 0x7e00, 0
  three c_u, VH, 0xffff, 0xfedc, 0
  three c_mu, VL, 0x00ff, 0xff00, 0
  three c_ms, VL, 0xfe00, 0x0200, 0
  pmm   0, 0, 0
  three c_s, VL, 0, 0, 0
  three c_u, VH, 0, 0, 0

  # ------------------------------------------------------------ 4. another setting, another mode
  li    gp, 0x2000
  li    a1, D1
  li    a5, P + 0x100
  sd    a1, 0(a5)
  li    s1, 3 << 32
  li    s2, (3 << 32) | ENV
  li    s3, ENV
  li    s5, 2 << 32
  li    s6, MPRV
  li    s7, MXR
  .rept 2                               # the second time with everything in the TLB and the cache
  # M mode: a5 the address, a0 with a tag of 16 bits, a3 with one of 7 bits
  li    a0, (P + 0x100) ^ (0xa5a5 << 48)
  li    a3, (P + 0x100) ^ (0xa400 << 48)
  li    a4, P + 0x100 + (0x01a5 << 48)  # what is left of a0 with 7 bits
  csrw  mseccfg, s1
  ld    a2, 0(a0)
  check a2, a1
  csrw  mseccfg, x0
  traps 5, a0, ld a2, 0(a0)
  csrw  mseccfg, s5
  ld    a2, 0(a3)
  check a2, a1
  traps 5, a4, ld a2, 0(a0)
  ld    a2, 0(a5)
  csrw  mseccfg, x0
  traps 7, a3, sd a1, 0(a3)
  li    a2, 0
  csrw  mseccfg, s1
  sd    a5, 0(a0)
  csrw  mseccfg, s5
  ld    a2, 0(a3)
  csrw  mseccfg, x0
  check a2, a5
  sd    a1, 0(a5)
  # M mode with MPRV and the rights of S mode, translated: menvcfg, MXR, MPRV
  li    t0, MPP_S | FS | SUM
  csrw  mstatus, t0
  li    a0, (VL + 0x100) ^ (0xa5a5 << 48)
  li    a4, VL + 0x100
  li    a2, 0
  csrw  menvcfg, s2
  csrs  mstatus, s6
  ld    a2, 0(a0)
  csrc  mstatus, s6
  check a2, a1
  csrs  mstatus, s6
  csrw  menvcfg, s3
  traps 13, a0, ld a2, 0(a0)            # the trap clears MPRV and sets MPP to M
  li    t0, MPP_S | FS | SUM | MPRV
  csrw  menvcfg, s2
  csrw  mstatus, t0
  ld    a2, 0(a0)
  csrs  mstatus, s7                     # MXR
  traps 13, a0, ld a2, 0(a0)
  li    t0, MPP_S | FS | SUM | MPRV | MXR
  csrw  mstatus, t0
  csrc  mstatus, s7
  ld    a2, 0(a0)
  csrc  mstatus, s6                     # without MPRV this is a physical address, and mseccfg is off
  traps 5, a0, ld a2, 0(a0)
  # and with those of U mode: another MPP is another register
  li    t0, MPP_S | FS | SUM | MPRV
  li    t1, 0x1800
  csrw  mstatus, t0
  ld    a2, 0(a0)
  csrc  mstatus, t1
  traps 13, a0, ld a2, 0(a0)
  li    t0, FS | SUM | MPRV
  csrw  mstatus, t0
  csrw  senvcfg, s2
  ld    a2, 0(a0)
  csrw  senvcfg, s3
  traps 15, a0, sd a2, 0(a0)
  # S mode: MXR
  pmm   0, 3, 0
  mode  1
  ld    a2, 0(a0)
  csrs  sstatus, s7
  traps 13, a0, ld a2, 0(a0)
  mode  1
  csrs  sstatus, s7
  csrc  sstatus, s7
  sd    a4, 0(a0)
  ld    a2, 0(a4)
  machine
  check a2, a4
  sd    a1, 0(a5)
  # S mode has its own setting, changes the one of U mode and goes there; the first instruction is the load
  pmm   3, 0, 0
  mode  1
  traps 13, a0, ld a2, 0(a0)
  mode  1
  li    t2, 3 << 32
  csrs  senvcfg, t2
  to_user
  ld    a2, 0(a0)
  machine
  check a2, a1
  pmm   3, 3, 3
  mode  1
  ld    a2, 0(a0)
  li    t2, 3 << 32
  csrc  senvcfg, t2
  to_user
  traps 13, a0, ld a2, 0(a0)
  # the first instruction of a trap handler is a load: U to S mode, S to M mode
  set   medeleg, 1 << 8
  la    t0, first
  csrw  stvec, t0
  pmm   0, 3, 0
  mode  0, 1
  li    a2, 0
  la    s4, 1f
  ecall                                 # with the setting of S mode
1:
  li    t0, 9
  check s11, t0
  check a2, a1
  pmm   3, 0, 3
  mode  0, 1
  ld    a2, 0(a0)
  la    s4, 1f
  ecall                                 # that has none here
1:
  expect 13, a0
  csrw  medeleg, x0
  la    t0, strap
  csrw  stvec, t0
  la    t0, first_m
  csrw  mtvec, t0
  li    a0, (P + 0x100) ^ (0xfedc << 48)  # a physical address
  pmm   3, 0, 0
  mode  1
  li    a2, 0
  la    s4, 1f
  ecall
1:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, 9
  check s11, t0
  check a2, a1
  # translation on and off in S mode: a tag on a virtual address of the program, then on the same physical one
  pmm   0, 3, 0
  la    a0, data
  ld    a2, 0(a0)
  li    t0, 0x7bcd << 48
  xor   a0, a0, t0
  csrr  t3, satp
  mode  1
  ld    a3, 0(a0)
  csrw  satp, x0
  ld    a4, 0(a0)
  csrw  satp, t3
  ld    a5, 0(a0)
  machine
  check a3, a2
  check a4, a2
  check a5, a2
  li    a5, P + 0x100
  .endr

  # ------------------------------------------------------------ 5. not masked, and devices
  li    gp, 0x3000
  pmm   3, 3, 3
  la    a0, target                      # jumps
  li    t0, 0x8001 << 48
  xor   a0, a0, t0
  la    s4, 1f
  jr    a0
1:
  li    t0, 1
  check s11, t0
  mode  1
  la    s4, 1f
  jr    a0
1:
  li    t0, 12
  check s11, t0
  li    t1, ALIAS
  add   a0, a0, t1
  mode  0, 1
  la    s4, 1f
  jr    a0
1:
  li    t0, 12
  check s11, t0
  # the operand of sfence.vma may be anything
  li    a0, (VL + 0x100) ^ (0x7777 << 48)
  li    a4, VL + 0x100
  mode  1
  ld    a2, 0(a0)
  sfence.vma a0, x0
  ld    a2, 0(a0)
  sfence.vma a4, x0
  ld    a2, 0(a0)
  machine
  check a2, a1
  # the timer, as a physical and as a virtual address
  li    a0, 0x02004000 ^ (0x9999 << 48)
  li    a4, 0x02004000
  li    a5, 0x7123456789abcdef
  sd    a5, 0(a0)
  ld    a2, 0(a4)
  check a2, a5
  li    a5, -1
  sd    a5, 0(a4)
  ld    a2, 0(a0)
  check a2, a5
  li    a5, 0x7123456789abcdee
  li    a4, VL + 0x6000
  li    a0, (VH + 0x6000) ^ (0x9999 << 48)
  .irp  u, 1, 0                         # S and U mode
  mode  \u, (1-\u)
  sd    a5, 0(a0)
  lw    a2, 4(a4)
  sw    a2, 0(a4)
  ld    a2, 0(a0)
  machine
  li    t0, 0x7123456771234567
  check a2, t0
  .endr
  li    a4, 0xffffc0006000              # M mode has no translation: zeros above, and no page there
  traps 7, a4, sd a5, 0(a0)
  li    a5, -1
  li    a4, 0x02004000
  sd    a5, 0(a4)
  j     pass
trapped:                                # a trap that is not expected
  j     fail

# runs the code at t1, which ends with an ecall, in context s0, with MXR = s1; comes back with s10 and s11
run:
  la    s4, 2f
  lbu   t0, 0(s0)
  lbu   t2, 1(s0)
  slli  t2, t2, 11
  li    t3, FS | SUM
  or    t2, t2, t3
  lbu   t3, 4(s0)
  slli  t3, t3, 17
  or    t2, t2, t3
  slli  t3, s1, 19
  or    t2, t2, t3
  li    t3, 3
  beq   t0, t3, 1f
  bnez  t0, 3f
  lbu   t3, 2(s0)                       # U mode with translation: the other page
  slli  t3, t3, 30
  add   t1, t1, t3
3:
  csrw  mstatus, t2
  csrw  mepc, t1
  mret
1:
  csrw  mstatus, t2                     # M mode: the first instruction behind it is that of the test
  jr    t1
2:
  la    s4, trapped
  ret

# mode, MPP, translation, traps to S mode, MPRV, mode of the access
contexts:
c_m:
  .byte 3, 0, 0, 0, 0, 3, 0, 0
  .byte 3, 1, 1, 0, 0, 3, 0, 0
  .byte 3, 3, 1, 0, 1, 3, 0, 0
c_sb:
  .byte 1, 1, 0, 0, 0, 1, 0, 0
c_s:
  .byte 1, 1, 1, 0, 0, 1, 0, 0
  .byte 1, 1, 1, 1, 0, 1, 0, 0
c_ub:
  .byte 0, 0, 0, 0, 0, 0, 0, 0
c_u:
  .byte 0, 0, 1, 0, 0, 0, 0, 0
  .byte 0, 0, 0, 1, 0, 0, 0, 0
  .byte 0, 0, 1, 1, 0, 0, 0, 0
  .byte 3, 1, 0, 0, 1, 1, 0, 0
c_ms:
  .byte 3, 1, 1, 0, 1, 1, 0, 0
  .byte 3, 0, 0, 0, 1, 0, 0, 0
c_mu:
  .byte 3, 0, 1, 0, 1, 0, 0, 0
  .byte 0xff
  .p2align 3
# address, memory that is watched, cause for loads and for stores, not aligned, number of operations
  .macro page_ a, m, l, s, mis, n
  .dword \a, \m
  .byte \l, \s, \mis, \n, 0, 0, 0, 0
  .endm
vpages:
  page_ VL, P, 0, 0, 0, OPS
  page_ VH, P, 0, 0, 0, OPS/2
  page_ VL+0x400, P+0x400, 0, 0, 1, 5
  page_ VH+0x1000, P, 13, 15, 0, 3
  page_ VL+0x1000, P, 13, 15, 0, 3
  page_ VH+0x2000, P+0x2000, 0, 15, 0, 7
  page_ VL+0x3000, P, 5, 7, 0, 3
  page_ VH+0x4000, P, 5, 7, 0, 3
  page_ VL+0x5000, P, 5, 7, 0, 3
  page_ VL^(1<<47), P, 13, 15, 0, 3
  page_ VH^(1<<47), P, 13, 15, 0, 3
  page_ VL^(1<<39), P, 13, 15, 0, 3
  .dword 0
ppages:
  page_ P, P, 0, 0, 0, OPS
  page_ P+0x400, P+0x400, 0, 0, 1, 5
  page_ P+0x3000, P, 5, 7, 0, 3
  page_ 0xff00000000, P, 5, 7, 0, 3
  page_ P^(1<<47), P, 5, 7, 0, 3
  page_ P^(1<<40), P, 5, 7, 0, 3
  .dword 0
tags:
  .half 0x0000, 0xffff, 0x8000, 0x7fff, 0x0001, 0x0100, 0x00ff, 0x0200, 0xfe00, 0x7e00, 0x8200, 0x01ff, 0xaa00, 0x5400, 0xc3a5, 0x3c00

  .macro op i1, i2, i3, i4              # a0 the address, a1 and fa1 the data, a2 the result, a3 the same place for lr
  .p2align 4
  \i1
  \i2
  \i3
  \i4
  ecall
  .endm
  .p2align 4
ops:
  op    "ld a2, 0(a0)"
  op    "lw a2, 0(a0)"
  op    "lh a2, 0(a0)"
  op    "lb a2, 0(a0)"
  op    "lwu a2, 0(a0)"
  op    "lhu a2, 0(a0)"
  op    "lbu a2, 0(a0)"
  op    "fld fa0, 0(a0)", "fmv.x.d a2, fa0"
  op    "flw fa0, 0(a0)", "fmv.x.d a2, fa0"
  op    "flh fa0, 0(a0)", "fmv.x.d a2, fa0"
  op    "sd a1, 0(a0)"
  op    "sw a1, 0(a0)"
  op    "sh a1, 0(a0)"
  op    "sb a1, 0(a0)"
  op    "fsd fa1, 0(a0)"
  op    "fsw fa1, 0(a0)"
  op    "fsh fa1, 0(a0)"
  op    "lr.d a2, (a0)"
  op    "lr.w a2, (a0)"
  op    "lr.d t0, (a3)", "sc.d a2, a1, (a0)"
  op    "lr.w t0, (a3)", "sc.w a2, a1, (a0)"
  op    "amoadd.d a2, a1, (a0)"
  op    "amoswap.w a2, a1, (a0)"
  op    "cbo.clean 0(a0)"
  op    "cbo.flush 0(a0)"
  op    "cbo.inval 0(a0)"
  op    "cbo.zero 0(a0)"
  op    "prefetch.w 0(a0)"
  op    ".option rvc", "c.ld a2, 0(a0)", "c.nop", ".option norvc"
  op    ".option rvc", "c.sd a1, 0(a0)", "c.nop", ".option norvc"
op_info:
  .byte 3, 2, 1, 0, 2, 1, 0, 3, 2, 1, 7, 6, 5, 4, 7, 6, 5, 3, 2, 7, 6, 7, 6, 24, 24, 24, 20, 28, 3, 7
  .p2align 3
  .equ  L32, 0xffffffff85868788
  .equ  S32, 0x8182838455667799
results:                                # a2 and the memory
  .dword D0, D0, L32, D0, 0xffffffffffff8788, D0, 0xffffffffffffff88, D0, 0x85868788, D0, 0x8788, D0, 0x88, D0, D0, D0, L32, D0, 0xffffffffffff8788, D0
  .dword MARK, D1, MARK, S32, MARK, 0x8182838485867799, MARK, 0x8182838485868799, MARK, D1, MARK, S32, MARK, 0x8182838485867799
  .dword D0, D0, L32, D0, 0, D1, 0, S32, D0, D0 + D1, L32, S32
  .dword MARK, D0, MARK, D0, MARK, D0, MARK, 0, MARK, D0, D0, D0, MARK, D1

# three pointers to one place: what one writes the others read, at once and after a while.  a2: 0, or the number of the check
places:
  .macro same r, v
  addi  a2, a2, 1
  bne   \r, \v, 9f
  .endm
  li    a2, 0
  li    a5, D1
  li    t4, 1
  li    t6, 24                          # rounds, each 8 bytes further
1:
  addi  a5, a5, 0x111
  sd    a5, 0(a0)
  ld    t0, 0(a3)
  ld    t1, 0(a4)
  same  t0, a5
  same  t1, a5
  not   t2, a5
  sd    t2, 0(a4)                       # two stores: the second one counts
  sd    a5, 0(a3)
  ld    t0, 0(a0)
  same  t0, a5
  sd    t2, 0(a3)
  lw    t0, 4(a0)
  srai  t1, t2, 32
  same  t0, t1
  lbu   t0, 2(a4)
  srli  t1, t2, 16
  andi  t1, t1, 0xff
  same  t0, t1
  sw    a5, 0(a0)                       # a load that needs several stores
  sw    a5, 4(a3)
  ld    t0, 0(a4)
  slli  t1, a5, 32
  slli  t3, a5, 32
  srli  t3, t3, 32
  or    t1, t1, t3
  same  t0, t1
  sb    t2, 3(a0)
  ld    t0, 0(a3)
  slli  t3, t2, 56
  srli  t3, t3, 32
  li    t5, 0xff << 24
  not   t5, t5
  and   t1, t1, t5
  or    t1, t1, t3
  same  t0, t1
  fmv.d.x fa0, a5
  fsd   fa0, 0(a3)
  fld   fa1, 0(a0)
  fmv.x.d t0, fa1
  same  t0, a5
  div   t3, a0, t4                      # the address of the store comes late, the load has taken the old value
  div   t3, t3, t4
  sd    t2, 0(t3)
  ld    t0, 0(a3)
  same  t0, t2
  div   t3, a3, t4
  div   t3, t3, t4
  sw    a5, 0(t3)
  lwu   t0, 0(a4)
  slli  t1, a5, 32
  srli  t1, t1, 32
  same  t0, t1
  sd    a5, 0(a4)
  amoadd.d t0, t4, (a0)
  same  t0, a5
  ld    t0, 0(a3)
  addi  t1, a5, 1
  same  t0, t1
  lr.d  t0, (a3)
  sc.d  t3, t2, (a0)
  same  t3, x0
  ld    t0, 0(a4)
  same  t0, t2
  sd    t2, 0(a0)
  cbo.zero (a3)
  ld    t0, 0(a4)
  same  t0, x0
  addi  a0, a0, 8
  addi  a3, a3, 8
  addi  a4, a4, 8
  li    a2, 0
  addi  t6, t6, -1
  bnez  t6, 1b
9:
  ecall

# two pointers to an array: 60 pages, a line further in each of them, written with one tag and read with both, two loads at a time
pages:
  li    a2, 0
  li    t6, 60
  li    t5, 0x1040
  li    a5, D1
  mv    t0, a0
1:
  sd    a5, 0(t0)
  sd    t6, 8(t0)
  add   t0, t0, t5
  add   a5, a5, t6
  addi  t6, t6, -1
  bnez  t6, 1b
  li    t6, 60
  li    a5, D1
  mv    t0, a0
  mv    t1, a3
1:
  ld    t2, 0(t0)
  ld    t3, 0(t1)
  lw    t4, 8(t1)
  add   t0, t0, t5
  add   t1, t1, t5
  same  t2, a5
  same  t3, a5
  same  t4, t6
  add   a5, a5, t6
  li    a2, 0
  addi  t6, t6, -1
  bnez  t6, 1b
9:
  ecall

  .p2align 6
target:                                 # nobody may arrive here
  .rept 16
  j     lost
  .endr
lost:
  li    gp, 0x3fff
  machine
  j     fail

bad:                                    # check << 28, context << 20, MXR << 18, length << 16, place in the list of pages << 8, operation
  slli  gp, gp, 28
  la    t0, contexts
  sub   t0, s0, t0
  slli  t0, t0, 17
  or    gp, gp, t0
  slli  t0, s1, 18
  or    gp, gp, t0
  slli  t0, s2, 16
  or    gp, gp, t0
  la    t0, vpages
  sub   t0, s3, t0
  slli  t0, t0, 5
  or    gp, gp, t0
  or    gp, gp, s6
fail:                                   # from any mode
  slli  a0, gp, 1
  ori   a0, a0, 1
  la    s4, 1f
  ecall
pass:
  li    a0, 1
1:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .p2align 2
trap:                                   # goes on at s4 in M mode
  li    t0, 3 << 30                     # U mode has other addresses for the program
  bltu  s4, t0, 1f
  li    t0, ALIAS
  sub   s4, s4, t0
1:
  li    t0, MPRV
  csrc  mstatus, t0
  li    t0, 0x1800
  csrs  mstatus, t0
  csrr  s11, mcause
  csrr  s10, mtval
  csrw  mepc, s4
  mret
  .p2align 2
first_m:
  ld    a2, 0(a0)
  j     trap
  .p2align 2
strap:                                  # S mode: a6 and a7, then M mode
  csrr  a6, scause
  csrr  a7, stval
  ecall
  .p2align 2
first:
  ld    a2, 0(a0)
  ecall

  .data
  .p2align 6
data:
  .dword 0x0123456789abcdef
  .p2align 12
root:
  .fill 512, 8, 0
level1:
  .fill 512, 8, 0
level0:
  .fill 512, 8, 0
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
