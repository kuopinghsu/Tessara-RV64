# Instructions without an effect: the hints of the base and of the compressed instructions (results for x0, shifts by 0, NTL, PAUSE), fences with
# fields that a core without finer fences has to ignore, and prefetches of every kind of address: not mapped, not canonical, a
# device, nothing at all.  In M, S and U mode none of them may trap or change a register; the registers hold the addresses.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"

  .macro regs op                       # \op number of the register, offset in the table
  .set  o, 0
  .irp  n, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
  \op   \n, %o
  .set  o, o + 8
  .endr
  .endm
  .altmacro
  .macro load n, o
  ld    x\n, \o(sp)
  .endm
  .macro check n, o
  ld    x3, \o(sp)
  bne   x3, x\n, fail
  .endm
  .macro prefetch n, o                 # .i, .r and .w, with offsets
  .word 0x00006013 | \n << 15
  .word 0x00106013 | \n << 15
  .word 0x00306013 | \n << 15
  .word 0x7e006013 | \n << 15
  .word 0x80106013 | \n << 15
  .word 0xfe306013 | \n << 15
  .word 0x00206013 | \n << 15          # no prefetch, but a result for x0 as well
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  csrw  menvcfg, x0                    # hints need no permission
  csrw  senvcfg, x0
  la    t0, root
  srli  t0, t0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  li    x4, 3                          # the mode; the exit code is one more
again:
  la    t0, root
  li    t1, (0x80000000 >> 2) | 0xcf   # the program, for S or for U mode
  bnez  x4, 1f
  ori   t1, t1, 0x10
1:
  sd    t1, 16(t0)
  sfence.vma
  li    t0, 0x1800
  csrc  mstatus, t0
  slli  t0, x4, 11
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  la    sp, table
  regs  load
  jal   ra, list
  regs  check
  ecall                                # back to M mode
  addi  x4, x4, -1
  li    t0, 2
  bne   x4, t0, 1f
  li    x4, 1                          # there is no mode 2
1:
  bgez  x4, again
  li    t0, 1
end:                                   # every mode can write there
  la    t1, tohost
2:
  sd    t0, 0(t1)
  j     2b
fail:
  slli  t0, x4, 1
  addi  t0, t0, 3
  j     end

  .balign 4
trap:                                  # only the ecall at the end of the list, or that of M mode
  csrr  t0, mcause
  addi  t0, t0, -8
  sub   t0, t0, x4
  bnez  t0, 1f
  csrr  t0, mepc
  addi  t0, t0, 4
  csrw  mepc, t0
  li    t0, 0x1800
  csrs  mstatus, t0
  mret
1:
  csrr  t1, mepc                       # for the log
  csrr  t1, mtval
  j     fail

  .balign 64
list:
  lui   x0, 0xfffff
  auipc x0, 0x80000
  addi  x0, x0, 1
  addi  x0, x31, -1
  slti  x0, x30, 1
  sltiu x0, x29, 1
  xori  x0, x28, -1
  ori   x0, x27, 4
  andi  x0, x26, 7
  slli  x0, x25, 63
  srli  x0, x24, 1
  srai  x0, x23, 32
  addiw x0, x22, 5
  slliw x0, x21, 31
  srliw x0, x20, 1
  sraiw x0, x19, 2
  add   x0, x0, x2                     # ntl.p1, ntl.pall, ntl.s1, ntl.all, before a load
  ld    x3, 0(sp)
  add   x0, x0, x3
  ld    x3, 8(sp)
  add   x0, x0, x4
  ld    x3, 16(sp)
  add   x0, x0, x5
  ld    x3, 24(sp)
  add   x0, x18, x17
  sub   x0, x18, x17
  sll   x0, x18, x17
  slt   x0, x18, x17
  sltu  x0, x18, x17
  xor   x0, x18, x17
  srl   x0, x18, x17
  sra   x0, x18, x17
  or    x0, x18, x17
  and   x0, x18, x17
  addw  x0, x18, x17
  subw  x0, x18, x17
  sllw  x0, x18, x17
  srlw  x0, x18, x17
  sraw  x0, x18, x17
  mul   x0, x18, x17                   # no hints, but nothing else either
  div   x0, x18, x0
  remw  x0, x18, x17
  sh1add x0, x18, x17
  andn  x0, x18, x17
  rev8  x0, x18
  # fences: pause; an empty set; every fm; rd and rs1; all bits
  .word 0x0100000f, 0x0000000f
  .irp  n, 1, 2, 4, 8, 15
  .word 0x0000000f | \n << 20, 0x0000000f | \n << 24, 0x0f00028f | \n << 20, 0x00f2800f | \n << 24
  .endr
  .irp  n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
  .word 0x0330000f | \n << 28
  .endr
  .word 0x0ff2828f, 0xffff8f8f
  .word 0x0000128f, 0x0002900f, 0xfff0100f, 0xffff9f8f   # fence.i
  regs  prefetch
  .option push
  .option rvc
  .half 0x0005, 0x107d                 # c.nop with a number
  .half 0x0281, 0x0f81                 # c.addi x5, x31 with 0
  .half 0x4015, 0x5001                 # c.li x0
  .half 0x6005, 0x707d                 # c.lui x0
  .half 0x8016, 0x807e                 # c.mv x0
  .half 0x900a, 0x900e, 0x9012, 0x9016, 0x907e   # c.ntl, c.add x0
  .half 0x0006, 0x107e, 0x0002, 0x0282, 0x0f82   # c.slli x0, and by 0
  .half 0x8001, 0x8381, 0x8401, 0x8781           # c.srli, c.srai by 0
  .balign 4
  .option pop
  jr    ra

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
root:
  .zero 4096
table:
  .dword 0, 1, -1, -8, 0x80000000, 0x80000fff, 0x80002001, 0x7fffffff
  .dword 0x100000, 0x02000000, 0x02004000, 0x0c000004, 0x10000000, 0x10001010, 0x10001000   # devices
  .dword 0x40000000, 0x3fffffffff, 0x4000000000, 0xffffffc000000000, 0x8000000000000000, 0x7fffffffffffffff
  .dword 0xc0000000, 0xffffffffff, 0x10000000000, 0x123456789abcdef0, 0xffffffff80000000, 0x5555555555555555
