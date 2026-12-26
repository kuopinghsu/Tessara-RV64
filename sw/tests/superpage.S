# Pages are replaced by larger ones, by smaller ones and by global ones without sfence.vma.  The old or the new translation may
# be used then, for every access, but nothing else: a TLB in which two entries match must not mix them.  After sfence.vma only
# the new one counts.  Data and instructions.  Without --cosim: Spike may choose another of the allowed translations.
  .option norelax
  .globl _start
  .section .text.init, "ax"
  .equ  PAGES, 12
  .equ  VA,    0x40600000              # 4 KiB pages: scattered from 0x80300000; 2 MiB: 0x80400000; 1 GiB: 0x80600000

  .macro touch mask, first, step       # pages first, first + step, ... : the number of the page behind it is allowed by the mask
  li    s5, \mask
  li    s6, \first
  li    s7, \step
  jal   ra, access
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  .irp  base, 0x80300000, 0x80400000, 0x80600000
  li    t0, \base                      # every page holds its own address and a function that returns it
  li    t1, 32
1:
  sd    t0, 0(t0)
  sext.w t2, t0
  ori   t2, t2, 0x537                  # lui a0, address
  sw    t2, 8(t0)
  li    t2, 0x8067                     # ret
  sw    t2, 12(t0)
  li    t2, 4096
  add   t0, t0, t2
  addi  t1, t1, -1
  bnez  t1, 1b
  .endr
  fence.i
  la    s0, root
  la    s1, level1
  la    s2, level0
  li    t0, (0x80000000 >> 12 << 10) | 0xcf
  sd    t0, 16(s0)
  srli  t0, s0, 12
  li    s3, 8 << 60
  or    s3, s3, t0
  csrw  satp, s3
  sfence.vma
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x0800
  csrs  mstatus, t0
  la    t0, supervisor
  csrw  mepc, t0
  mret

supervisor:
  li    gp, 3
  li    s11, 32                        # rounds.  Bits 0 to 2: global pages of 4 KiB, 2 MiB, 1 GiB; bit 3: another ASID; bit 4: order
round:
  # page table entries of this round
  li    t0, 0                          # level 0
  andi  s4, s11, 1
  slli  s4, s4, 5
  ori   s4, s4, 0xcf
1:
  slli  t1, t0, 2
  add   t1, t1, t0
  addi  t1, t1, 3
  andi  t1, t1, 31
  slli  t1, t1, 10
  li    t2, 0x80300000 >> 2
  add   t1, t1, t2
  or    t1, t1, s4
  slli  t2, t0, 3
  add   t2, t2, s2
  sd    t1, 0(t2)
  addi  t0, t0, 1
  li    t1, 32
  bne   t0, t1, 1b
  srli  s8, s2, 2
  ori   s8, s8, 1                      # pointer to level 0
  srli  s9, s1, 2
  ori   s9, s9, 1                      # pointer to level 1
  slli  a6, s11, 4
  andi  a6, a6, 0x20
  li    t0, (0x80400000 >> 2) | 0xcf
  or    a6, a6, t0                     # 2 MiB
  slli  a7, s11, 3
  andi  a7, a7, 0x20
  li    t0, (0x80000000 >> 2) | 0xcf
  or    a7, a7, t0                     # 1 GiB

  sd    s8, 24(s1)
  sd    s9, 8(s0)
  csrw  satp, s3
  sfence.vma
  touch 1, 0, 1
  touch 1, 1, 3
  # larger: 2 MiB
  sd    a6, 24(s1)
  fence
  jal   ra, other_asid
  andi  t0, s11, 16
  bnez  t0, 1f
  touch 3, 13, 1                       # pages that are not in the TLB first
1:
  touch 3, 0, 1
  touch 3, 0, 2
  # larger: 1 GiB
  sd    a7, 8(s0)
  fence
  touch 7, 14, 1
  touch 7, 0, 1
  touch 7, 1, 2
  sfence.vma
  touch 4, 0, 1
  # smaller again
  sd    s9, 8(s0)
  fence
  touch 6, 3, 2
  touch 6, 0, 1
  sd    s8, 24(s1)
  fence
  touch 7, 0, 3
  touch 7, 0, 1
  sfence.vma
  touch 1, 0, 1
  addi  s11, s11, -1
  bnez  s11, round
  li    a0, 1
  j     exit

other_asid:                            # the entries of the old address space stay, too
  andi  t0, s11, 8
  beqz  t0, 1f
  li    t0, 1 << 44
  xor   t0, t0, s3
  csrw  satp, t0
1:
  ret

access:
  mv    s10, ra
  addi  gp, gp, 2                      # number of the call, for the exit code
1:
  slli  t0, s6, 12
  li    t1, VA
  add   t0, t0, t1
  ld    a1, 0(t0)
  jal   t6, check
  slli  t0, s6, 12
  li    t1, VA
  add   t0, t0, t1
  jalr  ra, 8(t0)
  li    t1, 0xffffffff
  and   a1, a0, t1
  jal   t6, check
  add   s6, s6, s7
  li    t0, PAGES
  blt   s6, t0, 1b
  mv    ra, s10
  ret

check:                                 # is a1 a page that belongs to page s6?
  andi  t0, s5, 1
  beqz  t0, 1f
  slli  t1, s6, 2
  add   t1, t1, s6
  addi  t1, t1, 3
  andi  t1, t1, 31
  slli  t1, t1, 12
  li    t2, 0x80300000
  add   t1, t1, t2
  beq   t1, a1, 9f
1:
  slli  t1, s6, 12
  andi  t0, s5, 2
  beqz  t0, 1f
  li    t2, 0x80400000
  add   t2, t2, t1
  beq   t2, a1, 9f
1:
  andi  t0, s5, 4
  beqz  t0, 1f
  li    t2, 0x80600000
  add   t2, t2, t1
  beq   t2, a1, 9f
1:
  ori   a0, gp, 1
  j     exit
9:
  jr    t6

  .p2align 2
trap:                                  # none is expected
  csrr  a0, mcause
  addi  a0, a0, 0x700
  slli  a0, a0, 1
  ori   a0, a0, 1
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b
exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  .data
  .p2align 12
root:   .fill 512, 8, 0
level1: .fill 512, 8, 0
level0: .fill 512, 8, 0
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
