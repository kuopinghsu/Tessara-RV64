# Loads that need the bytes of a store shortly before them.  Such a load waits in the load queue, starts before the data are in the
# store queue, or passes a store that goes to another page (see "Store-to-load forwarding" in docs/architecture.md).  Each case runs with
# many distances between its instructions, so that each stage of the pipelines meets the others:
#   1  the data of the store come from a load that misses the cache: their announcement is taken back
#   2  store and load are on the wrong path of a branch, and the right path uses the same places of the queues
#   3  two stores to the same place, data and address of both early or late
#   4  bytes from two stores, or from a store and the cache
#   5  atomics, cbo.zero, fences and accesses to a device between store and load
#   6  two virtual addresses of one page; stores with the same offset in other pages, before and behind a store that matches
#   7  addresses of stores that come late, at distances from the load that change
#   8  more stores than the store queue has places, while a load waits
#   9  floating point: a value of 32 bits has ones above it in the register
#   10 a store that ends with an access fault, with the offset of the load, alone and behind a store that matches
# All loads are compared with values that do not come from there, and in lockstep with Spike.
  .option norelax
  .option norvc
  .option arch, +zicboz
  .globl _start
  .section .text.init, "ax"
  .equ  FAR, 0x80400000                # lines that are used once: 3 pages and a line apart, no stream for the prefetcher
  .equ  STEP, 3 * 4096 + 64
  .equ  ALIAS, 0x40000000              # from an address to its other virtual address

  .macro late reg, n                   # n cycles more
  .rept \n
  addi  \reg, \reg, 0
  .endr
  .endm
  .macro rnd                           # s5: the next random number
  slli  t5, s5, 13
  xor   s5, s5, t5
  srli  t5, s5, 7
  xor   s5, s5, t5
  slli  t5, s5, 17
  xor   s5, s5, t5
  .endm
  .macro next
  addi  gp, gp, 2
  .endm

  # stores in s0 as fast as they go, and in s9 one after the other
  .macro part st1, o1, st2, o2, ld, o, n
  mv    t1, s5
  not   t2, s5
  late  t1, \n
  \st1  t1, \o1(s0)
  \st2  t2, \o2(s0)
  \ld   t3, \o(s0)
  addi  t4, t3, 1
  sd    t4, 16(s0)
  ld    t6, 16(s0)
  fence
  \st1  t1, \o1(s9)
  fence
  \st2  t2, \o2(s9)
  fence
  \ld   t4, \o(s9)
  addi  t4, t4, 1
  bne   t6, t4, fail
  rnd
  .endm

_start:
  li    gp, 3
  li    tp, 0
  la    t0, trap
  csrw  mtvec, t0
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0
  li    t0, 0x80                       # cbo.zero in S mode
  csrs  menvcfg, t0
  la    t1, root                       # pages of 1 GiB: devices, addresses behind the memory, memory, and the memory once more
  li    t0, 0xc7
  sd    t0, 0(t1)
  li    t0, 0x300000c7
  sd    t0, 8(t1)
  li    t0, 0x200000cf
  sd    t0, 16(t1)
  li    t0, 0x200000c7
  sd    t0, 24(t1)
  srli  t1, t1, 12
  li    t0, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x6800                     # S mode, FP on
  csrs  mstatus, t0
  la    t0, 1f
  csrw  mepc, t0
  mret
1:
  la    s0, buf
  li    t0, ALIAS
  add   s1, s0, t0                     # the same page
  li    t0, 4096
  add   s2, s0, t0                     # other pages
  add   s3, s2, t0
  li    s5, 0x9e3779b97f4a7c15
  li    s6, FAR
  li    s7, STEP
  li    s8, 1
  addi  s9, s0, 128
  li    s10, 0x10000000                # register 7 of the UART keeps what is written
  li    s11, 0x12345

  # ---- 1
  li    s4, 3
1:
  .set  n, 0
  .rept 24
  .balign 16
  ld    t1, 0(s6)
  .if   n & 7
  add   t1, t1, s5
  late  t1, (n & 7) - 1
  .endif
  mv    t4, s0
  late  t4, n / 8
  sd    t1, 0(t4)
  ld    t2, 0(s0)
  addi  t2, t2, 1
  sw    t2, 8(s0)
  lw    t3, 8(s0)
  addiw t4, t1, 1
  bne   t3, t4, fail
  add   s6, s6, s7
  rnd
  .set  n, n + 1
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 2
  li    s4, 24
1:
  .set  n, 0
  .rept 12
  rnd
  andi  t0, s5, 1
  mul   t6, s5, s11
  .if   n & 1
  mul   t6, t6, s8
  .endif
  neg   a0, t0
  late  t0, n
  beqz  t0, 2f
  sd    t6, 0(s0)
  ld    t2, 0(s0)
  addi  t2, t2, 1
  sd    t2, 8(s0)
  ld    t3, 8(s0)
  j     3f
2:
  sd    s5, 0(s0)
  ld    t2, 0(s0)
  addi  t2, t2, 7
  sd    t2, 8(s0)
  ld    t3, 8(s0)
3:
  addi  a1, t6, 1
  addi  a2, s5, 7
  and   a1, a1, a0
  andn  a2, a2, a0
  or    a1, a1, a2
  bne   t3, a1, fail
  # the branch is between the store and the load
  rnd
  andi  t0, s5, 1
  mul   t6, s5, s11
  add   a1, t6, t0
  sd    t6, 0(s0)
  late  t0, n
  beqz  t0, 2f
  ld    t2, 0(s0)
  addi  t2, t2, 1
  sd    t2, 0(s0)
2:
  ld    t3, 0(s0)
  bne   t3, a1, fail
  .set  n, n + 1
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 3
  li    s4, 3
1:
  .irp  da, 0, 2, 5, 9
  .irp  db, 0, 2, 5, 9
  .irp  aa, 0, 7
  .irp  ab, 0, 3, 8
  mv    t1, s5
  not   t2, s5
  mv    a1, s0
  mv    a2, s0
  late  t1, \da
  late  t2, \db
  late  a1, \aa
  late  a2, \ab
  sd    t1, 0(a1)
  sd    t2, 0(a2)
  ld    t3, 0(s0)
  not   t4, s5
  bne   t3, t4, fail
  rnd
  .endr
  .endr
  .endr
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 4
  li    s4, 3
1:
  .irp  n, 0, 1, 2, 3, 5, 8
  part  sd, 0, sb, 3, ld, 0, \n
  part  sw, 0, sw, 4, ld, 0, \n
  part  sw, 4, sw, 0, ld, 0, \n
  part  sd, 0, sw, 4, lw, 4, \n
  part  sd, 0, sw, 4, lw, 0, \n
  part  sb, 1, sb, 0, lhu, 0, \n
  part  sh, 2, sd, 0, lw, 0, \n
  part  sd, 0, sh, 6, lbu, 7, \n
  part  sd, 0, sh, 6, lbu, 5, \n
  part  sb, 5, sb, 5, lb, 5, \n
  part  sb, 7, sb, 2, ld, 0, \n
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 5
  li    s4, 3
1:
  .set  n, 0
  .rept 8
  mv    t1, s5
  late  t1, n
  sd    t1, 0(s0)
  amoadd.d t2, s11, (s0)
  ld    t3, 0(s0)
  add   t4, t1, s11
  bne   t2, t1, fail
  bne   t3, t4, fail
  rnd
  mv    t1, s5
  late  t1, n
  sd    t1, 0(s0)
  lr.d  t2, (s0)
  sc.d  t3, s11, (s0)
  ld    t4, 0(s0)
  bne   t2, t1, fail
  bnez  t3, 2f                         # it may fail
  bne   t4, s11, fail
2:
  rnd
  mv    t1, s5
  late  t1, n
  sd    t1, 0(s0)
  sb    t1, 7(s10)
  ld    t3, 0(s0)
  lbu   t2, 7(s10)
  zext.b t4, s5
  bne   t3, s5, fail
  bne   t2, t4, fail
  rnd
  mv    t1, s5
  late  t1, n
  sd    t1, 0(s0)
  sd    t1, 8(s0)
  cbo.zero (s0)
  ld    t2, 0(s0)
  sd    t1, 0(s0)
  ld    t3, 0(s0)
  ld    t4, 8(s0)
  bnez  t2, fail
  bnez  t4, fail
  bne   t3, s5, fail
  rnd
  mv    t1, s5
  late  t1, n
  sd    t1, 0(s0)
  fence
  ld    t2, 0(s0)
  addi  t2, t2, 1
  sd    t2, 0(s0)
  fence w, r
  ld    t3, 0(s0)
  addi  t1, t1, 1
  bne   t3, t1, fail
  rnd
  .set  n, n + 1
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 6: a division keeps the stores in the queue; s1 is the other address of s0, s2 and s3 are other pages
  li    s4, 3
1:
  .irp  n, 0, 1, 3, 6
  .irp  m, 0, 2, 9
  div   a3, s5, s8
  mv    t1, s5
  not   t2, s5
  mv    a1, s0
  late  t1, \n
  late  a1, \m
  sd    t1, 0(a1)
  sd    t2, 0(s2)
  ld    t3, 0(s1)
  ld    t4, 0(s2)
  bne   t3, s5, fail
  bne   t4, t2, fail
  bne   a3, s5, fail
  rnd                                  # two other pages behind the store that matches
  div   a3, s5, s8
  mv    t1, s5
  not   t2, s5
  mv    a1, s1
  mv    a2, s3
  late  t1, \n
  late  a1, \m
  late  a2, \n
  sd    t1, 0(a1)
  sd    t2, 0(s2)
  sd    t2, 0(a2)
  ld    t3, 0(s0)
  lw    t4, 4(s0)
  bne   t3, s5, fail
  srai  t6, s5, 32
  bne   t4, t6, fail
  bne   a3, s5, fail
  rnd                                  # the other pages are older; a part of the bytes
  div   a3, s5, s8
  not   t2, s5
  mv    t1, s5
  late  t1, \n
  sd    t2, 0(s2)
  sd    t2, 0(s3)
  sb    t1, 0(s0)
  lbu   t3, 0(s1)
  sd    t2, 0(s2)
  ld    t4, 0(s0)
  zext.b t6, s5
  bne   t3, t6, fail
  zext.b t4, t4
  bne   t4, t6, fail
  bne   a3, s5, fail
  rnd                                  # other pages only: the load reads the cache, or misses
  ld    t1, 0(s1)
  div   a3, s5, s8
  mv    a2, s3
  late  a2, \m
  sd    t2, 0(s2)
  sd    t2, 0(a2)
  sd    t2, 64(s6)
  ld    t3, 0(s0)
  add   t4, s6, s7
  ld    t6, 0(t4)
  sd    t3, 8(s2)
  bne   t3, t1, fail
  bnez  t6, fail
  bne   a3, s5, fail
  add   s6, s6, s7
  rnd
  .endr
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 7: a2 and a3 are what 16(s0) and 40(s0) have
  sd    x0, 16(s0)
  sd    x0, 40(s0)
  li    a2, 0
  li    a3, 0
  li    s4, 60
1:
  .set  n, 0
  .rept 6
  rnd
  andi  t0, s5, 7
  mul   t0, t0, s8
  sh3add t1, t0, s0
  sd    s5, 0(t1)
  .rept n
  sd    x0, 64(s0)
  .endr
  srli  t2, s5, 20
  andi  t2, t2, 7
  .rept n & 1
  mul   t2, t2, s8
  .endr
  sh3add t3, t2, s0
  sw    s11, 4(t3)
  ld    t4, 16(s0)
  ld    t6, 40(s0)
  .irp  o, 2, 5
  addi  a4, t0, -\o                    # a2 = (t0 == 2) ? s5 : a2, then the upper half = (t2 == 2) ? s11 : itself
  seqz  a4, a4
  neg   a4, a4
  and   a5, s5, a4
  .if   \o == 2
  andn  a2, a2, a4
  or    a2, a2, a5
  .else
  andn  a3, a3, a4
  or    a3, a3, a5
  .endif
  addi  a4, t2, -\o
  seqz  a4, a4
  neg   a4, a4
  slli  a4, a4, 32
  slli  a5, s11, 32
  and   a5, a5, a4
  .if   \o == 2
  andn  a2, a2, a4
  or    a2, a2, a5
  .else
  andn  a3, a3, a4
  or    a3, a3, a5
  .endif
  .endr
  bne   t4, a2, fail
  bne   t6, a3, fail
  .set  n, n + 1
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 8
  li    s4, 8
1:
  .irp  n, 0, 3, 20
  sd    x0, 0(s0)
  div   t1, s5, s8
  late  t1, \n
  sb    t1, 1(s0)
  ld    t2, 0(s0)
  .set  o, 128
  .rept 40
  sd    t2, o(s0)
  .set  o, o + 8
  .endr
  ld    t3, 128(s0)
  ld    t4, 128 + 39 * 8(s0)
  zext.b t6, s5
  slli  t6, t6, 8
  bne   t2, t6, fail
  bne   t3, t6, fail
  bne   t4, t6, fail
  rnd
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  li    t0, 0                          # as case 4 has left it
  sd    t0, 0(s9)
  next

  # ---- 9
  li    s4, 4
1:
  .set  n, 0
  .rept 6
  fmv.w.x ft1, s5
  .rept n
  fsgnj.s ft1, ft1, ft1
  .endr
  fsw   ft1, 4(s0)
  flw   ft2, 4(s0)
  fmv.x.d t1, ft2
  lwu   t2, 4(s0)
  li    t3, -1
  slli  t3, t3, 32
  slli  t4, s5, 32
  srli  t4, t4, 32
  bne   t2, t4, fail
  or    t3, t3, t4
  bne   t1, t3, fail
  rnd
  fmv.d.x ft1, s5
  .rept n
  fsgnj.d ft1, ft1, ft1
  .endr
  fsd   ft1, 8(s0)
  ld    t1, 8(s0)
  addi  t1, t1, 1
  sd    t1, 8(s0)
  fld   ft2, 8(s0)
  fsgnj.d ft2, ft2, ft2
  fsd   ft2, 16(s0)
  fld   ft3, 16(s0)
  fmv.x.d t2, ft3
  addi  t3, s5, 1
  bne   t2, t3, fail
  rnd
  .set  n, n + 1
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b
  next

  # ---- 10: a division keeps the stores from their traps; a2 is what 0(s0) has
  li    a0, 0x70000000                 # physical address 0xf0000000, neither memory nor device
  mv    a2, s5
  sd    a2, 0(s0)
  li    s4, 3
1:
  .irp  n, 0, 1, 2, 5
  li    tp, 2
  div   a3, s5, s8
  mv    t1, s5
  late  t1, \n
  sd    t1, 0(a0)
  ld    t3, 0(s0)
  bne   t3, a2, fail
  bne   a3, s5, fail
  rnd
  div   a3, s5, s8
  mv    a2, s5
  not   t2, s5
  late  a2, \n
  sd    a2, 0(s0)
  sd    t2, 0(a0)
  ld    t3, 0(s0)
  bne   t3, s5, fail
  bne   a3, s5, fail
  bnez  tp, fail
  rnd
  .endr
  addi  s4, s4, -1
  bnez  s4, 1b

  li    gp, 1
  j     done
  .balign 4
trap:                                  # tp: refused stores that are still to come
  beqz  tp, fail
  addi  tp, tp, -1
  csrr  t6, mcause
  addi  t6, t6, -7
  bnez  t6, fail
  csrr  t6, mepc
  addi  t6, t6, 4
  csrw  mepc, t6
  mret
fail:
  nop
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
  .bss
  .balign 4096
root: .fill 512, 8, 0
buf: .fill 3 * 512, 8, 0
