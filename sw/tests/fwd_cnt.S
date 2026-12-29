# Event LD_FWD: only loads that retire with the data of a waiting store count.  Three loops of 100 rounds with a store and a load
# of the same byte right behind it, while an older division keeps the store in the queue:
#   1  memory: the load takes the data of the store.  At least 50 loads count
#   2  a register of the UART: the load reads the device.  None counts
#   3  a page of the type NC (Svpbmt), whose memory the store reaches through another page that may be cached: the load reads the
#      bus.  None counts.  The value may be an old one and goes to x0
# A test that fails leaves its number in gp.  The three counts are in s2, s3 and s4.
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  LD_FWD, 29                     # as in sw/include/tessara_pmu.h

  .macro run store, load, rd
  li    t0, 100
  csrw  mhpmcounter3, x0
  li    t1, LD_FWD
  csrw  mhpmevent3, t1
  .balign 64
1:
  andi  t2, t0, 0xff
  divu  t4, t5, t6
  nop
  nop
  sb    t2, 7(\store)
  lbu   \rd, 7(\load)
  addi  t0, t0, -1
  bnez  t0, 1b
  csrw  mhpmevent3, x0
  .endm

_start:
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  la    s10, buf
  li    t5, 0x7fffffffffffffff
  li    t6, 3
  run   s10, s10, t1
  csrr  s2, mhpmcounter3
  li    s11, 0x10000000
  run   s11, s11, t1
  csrr  s3, mhpmcounter3

  li    t0, 1 << 62                    # menvcfg.PBMTE
  csrw  menvcfg, t0
  la    t1, root
  li    t2, (0x80000000 >> 2) | 0xcf   # 1 GiB at 0x80000000: itself
  sd    t2, 16(t1)
  li    t2, (1 << 61) | (0x80000000 >> 2) | 0xcf  # 1 GiB at 0x40000000: the same memory, NC
  sd    t2, 8(t1)
  srli  t1, t1, 12
  li    t2, 8 << 60
  or    t1, t1, t2
  csrw  satp, t1
  sfence.vma
  li    t2, 0x40000000
  sub   s11, s10, t2                   # the same place through the other page
  li    t0, 0x1800                     # loads and stores of M mode as in S mode: MPP = S, MPRV = 1
  csrc  mstatus, t0
  li    t0, 0x20800
  csrs  mstatus, t0
  run   s10, s11, x0
  li    t0, 0x20000
  csrc  mstatus, t0
  csrr  s4, mhpmcounter3

  li    gp, 1
  li    t0, 50
  bltu  s2, t0, fail
  li    gp, 2
  bnez  s3, fail
  li    gp, 3
  bnez  s4, fail
  li    gp, 1
  j     done
trap:
  li    gp, 99
fail:
  slli  gp, gp, 1
  ori   gp, gp, 1
done:
  la    t0, tohost
  sd    gp, 0(t0)
9: j    9b

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
root: .fill 512, 8, 0
buf:  .fill 512, 8, 0
