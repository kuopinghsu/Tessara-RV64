# What the events of the counters mean: programs that produce a known number of each.  The number of an event is the one of
# rtl/lv_pkg.sv and sw/include/tessara_pmu.h.  What depends on predictions or on the time of the memory is compared with a range,
# sums of events exactly.  For the default sizes of the core, a data cache of 16 to 64 KiB and 8 counters.  The registers of the counters are tested in hpm.S.
#include "../include/tessara_pmu.h"
  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
  .equ  AREA, 0x80400000               # 64 lines, 3 pages and 1 line apart: another set for each, no stream for the prefetcher
  .equ  STEP, 3 * 4096 + 64
  .equ  PAGE, 0x80600000               # one page, line after line; for the lines that are written back 128 KiB, twice the largest data cache
  .equ  WBLN, 2048
  .equ  VPAG, 0x80800000               # 512 pages that have their own entries in the page table
  .equ  CMP, 0x02004000                # mtimecmp
  .equ  MTIME, 0x0200bff8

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
  .macro trapping cause, op:vararg     # this instruction traps, the program goes on behind it
  li    s1, \cause
  li    s3, 0
  la    s4, .Li\@
  \op
  j     fail
.Li\@:
  beqz  s3, fail
  .endm
  .macro settle                        # until everything before has been counted: 1 fence, 122 instructions, 60 branches
  fence
  li    a7, 60
.Ls\@:
  addi  a7, a7, -1
  bnez  a7, .Ls\@
  .endm
  .macro next
  addi  gp, gp, 2
  .endm
  .macro start evs:vararg              # counters 3, 4 ... count these events from zero on
  settle
  li    t0, -1
  csrw  mcountinhibit, t0
  .set  cn, 3
  .irp  e, \evs
  li    t0, \e
  csrw  0x320 + cn, t0
  csrw  0xB00 + cn, x0
  .set  cn, cn + 1
  .endr
  csrw  mcountinhibit, x0
  .endm
  .macro stop
  settle
  li    t0, -1
  csrw  mcountinhibit, t0
  .endm
  .macro exact c, val
  li    t6, \val
  csrr  t5, 0xB00 + \c
  bne   t5, t6, fail
  .endm
  .macro within c, lo, hi
  csrr  t5, 0xB00 + \c
  li    t6, \lo
  bltu  t5, t6, fail
  li    t6, \hi
  bltu  t6, t5, fail
  .endm
  .macro most a, b                     # counter a has more than half of counter b
  csrr  t5, 0xB00 + \a
  csrr  t6, 0xB00 + \b
  slli  t5, t5, 1
  bleu  t5, t6, fail
  .endm
  .macro flush first, step             # 64 lines leave the cache
  li    a0, \first
  li    a1, 64
  li    a2, \step
.Lf\@:
  .insn i 0x0f, 2, x0, a0, 2           # cbo.flush
  add   a0, a0, a2
  addi  a1, a1, -1
  bnez  a1, .Lf\@
  fence
  .endm
  .macro walk op                       # an access to each of the 64 lines; op: "instruction" or "instruction; instruction"
  li    a0, AREA
  li    a1, 64
  li    a2, STEP
.Lw\@:
  \op
  add   a0, a0, a2
  addi  a1, a1, -1
  bnez  a1, .Lw\@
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
  li    t0, 0x6000
  csrs  mstatus, t0                    # FP on
  li    s7, 0x9e3779b97f4a7c15         # random numbers
  # a list through the 64 lines
  li    a2, STEP
  walk  "add a3, a0, a2; sd a3, 0(a0)"
  # page tables: the first 2 MiB with the program, 512 pages from VPAG on; each page of these begins with a return
  la    t0, root
  la    t1, l1
  la    t2, l0
  srli  t3, t1, 2
  ori   t3, t3, 1
  sd    t3, 16(t0)
  li    t3, (0x80000000 >> 2) | 0xcf
  sd    t3, 0(t1)
  srli  t3, t2, 2
  ori   t3, t3, 1
  sd    t3, 32(t1)
  li    t3, (VPAG >> 2) | 0xcf
  li    t4, 512
  li    t5, VPAG
  li    t6, 0x00008067                 # ret, in another line of every page
  li    a0, 4096
  li    a1, 4096 + 64
1:
  sd    t3, 0(t2)
  sw    t6, 0(t5)
  addi  t3, t3, 1024
  addi  t2, t2, 8
  add   t5, t5, a1
  andi  a2, t4, 63
  addi  t4, t4, -1
  li    a3, 1
  bne   a2, a3, 2f                     # after 64 pages again at line 0
  sub   t5, t5, a0
2:
  bnez  t4, 1b
  la    t2, l0                         # the last 16 pages do not exist
  li    t3, 4096 - 128
  add   t2, t2, t3
  li    t3, 16
1:
  sd    x0, 0(t2)
  addi  t2, t2, 8
  addi  t3, t3, -1
  bnez  t3, 1b
  fence.i
  li    s6, 2
again:
  # 1: the slots of dispatch: all of them are counted once.  s11 becomes the number of instructions per cycle
  flush AREA, STEP
  fence.i
  start 16, 1, 17, 18, 19, 20, 2, 104
  jal   ra, divs
  jal   ra, chase
  jal   ra, cold
  jal   ra, rnd
  stop
  csrr  s2, mhpmcounter3
  csrr  s3, mhpmcounter4
  csrr  s4, mhpmcounter5
  csrr  s5, mhpmcounter6
  csrr  s8, mhpmcounter7
  csrr  s9, mhpmcounter8
  csrr  s10, mhpmcounter9
  add   t0, s4, s5
  add   t0, t0, s8
  add   t0, t0, s9
  bne   t0, s2, fail
  remu  t0, s2, s3
  bnez  t0, fail
  divu  s11, s2, s3
  addi  t0, s11, -1                    # 1, 2 or 4
  and   t0, t0, s11
  bnez  t0, fail
  bltu  s4, s10, fail                  # everything that retires has been dispatched
  exact 10, 0
  next
  # each class has its program
  start 16, 19, 21
  jal   ra, divs
  stop
  most  4, 3                           # behind dispatch
  most  4, 5
  csrr  t0, mhpmcounter5
  csrr  t1, mhpmcounter4
  slli  t0, t0, 2
  bgtu  t0, t1, fail                   # ... but not because of the memory
  next
  flush AREA, STEP
  start 16, 19, 21
  jal   ra, chase
  stop
  most  4, 3
  most  5, 4                           # because of the memory
  next
  fence.i
  start 16, 18, 5, 33, 84, 34, 32, 40
  jal   ra, cold
  stop
  most  4, 3                           # in front of it
  within 5, 48, 80                     # 64 lines; the front end runs ahead and requests some of them before the counters start
  csrr  t0, mhpmcounter5
  csrr  t1, mhpmcounter6
  add   t0, t0, t1
  csrr  t1, mhpmcounter7               # misses and requests in advance: all on the bus, but for some that are between the two at the start or end
  sub   t0, t0, t1
  addi  t0, t0, 4
  sltiu t0, t0, 9
  beqz  t0, fail
  within 8, 640, 100000
  within 9, 64, 1000
  next
  start 20, 17, 2, 4, 42, 43, 44, 26
  jal   ra, rnd
  stop
  within 7, 50, 150                    # half of 200
  within 10, 400, 900
  csrr  t0, mhpmcounter7
  csrr  t1, mhpmcounter8
  csrr  t2, mhpmcounter9
  add   t1, t1, t2
  csrr  t2, mhpmcounter6
  add   t0, t0, t1
  bne   t0, t2, fail
  csrr  t0, mhpmcounter3               # wrong paths and restarts cost at least 5 cycles for each of 50
  csrr  t1, mhpmcounter4
  add   t0, t0, t1
  csrr  t1, mhpmcounter5
  sub   t0, t0, t1
  li    t1, 250
  mul   t1, t1, s11
  bltu  t0, t1, fail
  next
  # 2: what retires
  start 25, 31, 27, 8, 9, 2, 26, 3
  la    a0, data
  li    a1, 50
1:
  jal   ra, 2f
  fld   fa0, 0(a0)
  fadd.d fa1, fa0, fa0
  feq.d a2, fa0, fa1
  fsd   fa1, 8(a0)
  addi  a1, a1, -1
  bnez  a1, 1b
  j     3f
2:
  ret
3:
  stop
  exact 3, 50 + 50 + 50 + 1 + 60
  exact 4, 50
  exact 5, 100
  exact 6, 50
  exact 7, 50
  within 8, 2 + 50 * 8 + 1 + 122 + 1, 2 + 50 * 8 + 1 + 122 + 4      # la: two; li and the csrw
  within 9, 110, 170
  within 10, 160, 280
  next
  # 3: jumps to other places than predicted
  start 4, 43, 44, 42, 41
  li    a1, 20
1:
  jal   ra, 3f
  j     fail
3:
  la    ra, 4f
  ret                                  # not to where the call was
4:
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  within 4, 20, 24
  csrr  t0, mhpmcounter4
  csrr  t1, mhpmcounter5
  csrr  t2, mhpmcounter6
  add   t0, t0, t1
  add   t0, t0, t2
  csrr  t1, mhpmcounter3
  bne   t0, t1, fail
  next
  start 4, 43, 44, 42, 41
  li    a1, 64
  mv    a0, s7
1:
  slli  a2, a0, 13
  xor   a0, a0, a2
  srli  a2, a0, 7
  xor   a0, a0, a2
  slli  a2, a0, 17
  xor   a0, a0, a2
  srli  a2, a0, 20
  andi  a2, a2, 48
  la    a3, 2f
  add   a3, a3, a2
  jr    a3
  .balign 16
2:
  .rept 4
  addi  a4, a4, 1
  j     3f
  .balign 16
  .endr
3:
  addi  a1, a1, -1
  bnez  a1, 1b
  mv    s7, a0
  stop
  within 5, 20, 64                     # three quarters of 64
  exact 4, 0
  next
  # taken branches that have never been executed: mispredicted, or the decode stage follows them because the direction tables call them taken
  li    t0, 1
  beq   s6, t0, 1f
  start 41, 4, 42, 40
  .rept 64
  beq   x0, x0, 2f
  nop
2:
  .endr
  stop
  csrr  t2, mhpmcounter6
  csrr  t0, mhpmcounter3
  add   t0, t0, t2
  addi  t0, t0, -40                    # 40 to 80
  sltiu t0, t0, 41
  beqz  t0, fail
  csrr  t0, mhpmcounter5
  add   t0, t0, t2
  addi  t0, t0, -40
  sltiu t0, t0, 41
  beqz  t0, fail
  start 40, 4                          # jumps that have never been executed: the decode stage corrects the prediction
  .rept 64
  j     2f
  nop
2:
  .endr
  stop
  within 3, 40, 80
1:
  next
  # 4: loads that miss, one for every line; no requests in advance
  flush AREA, STEP
  start 28, 6, 74, 75, 85, 8, 23, 80
  fence                                # no load runs ahead and requests its line before the counters start
  walk  "ld a3, 0(a0)"
  stop
  exact 3, 64
  exact 4, 64
  exact 5, 0
  exact 6, 0
  exact 7, 64
  exact 8, 64
  within 9, 64 * 10, 1000000
  csrr  t0, mhpmcounter9
  csrr  t1, mhpmcounter10
  bltu  t0, t1, fail                   # the sum is not smaller than the cycles with at least one
  next
  start 28, 6, 85, 83, 87              # now they are in the cache
  walk  "ld a3, 0(a0)"
  stop
  exact 3, 0
  exact 4, 0
  exact 5, 0
  next
  # many misses at the same time: all miss registers in use
  flush AREA, STEP
  li    a0, AREA
  li    a2, STEP
  start 23, 80, 81, 67, 24, 88, 85, 87
  fence                                # no load runs ahead and requests its line before the counters start
  .rept 48
  ld    a3, 0(a0)
  add   a0, a0, a2
  .endr
  stop
  within 5, 100, 1000000
  within 6, 1, 1000000
  exact 9, 48
  within 4, 100, 1000000
  csrr  t0, mhpmcounter3               # on average more than two at the same time
  csrr  t1, mhpmcounter4
  slli  t1, t1, 1
  bltu  t0, t1, fail
  csrr  t0, mhpmcounter7
  csrr  t1, mhpmcounter8
  bltu  t0, t1, fail
  within 10, 4 * 48, 4 * 48 + 80       # 4 beats for each line, also for some lines of the program
  next
  # stores that miss, and the lines written back
  flush AREA, STEP
  start 74, 6, 9, 28, 85, 77, 90, 110
  walk  "sd a0, 8(a0)"
  stop
  exact 3, 64
  exact 4, 64
  exact 5, 64
  exact 6, 0
  exact 7, 64
  exact 8, 0
  exact 9, 0
  exact 10, 0
  next
  start 77, 90, 92, 91, 110, 85, 93, 9
  walk  ".insn i 0x0f, 2, x0, a0, 1"     # cbo.clean
  stop
  exact 3, 64
  exact 4, 64
  exact 5, 256
  exact 6, 0
  exact 7, 64
  exact 8, 0
  exact 9, 0                           # nothing else is on the bus
  exact 10, 0
  next
  # two stores for every entry of the store buffer
  start 79, 9, 78
  walk  "sd a0, 8(a0); sd x0, 16(a0); sd x0, 24(a0)"
  stop
  within 3, 32, 128
  exact 4, 192
  next
  # a page from its beginning to its end: most of the lines come before they are needed, and the program reaches them
  flush PAGE, 64
  start 75, 76, 6, 85, 8, 28
  fence                                # no load runs ahead and requests its line before the counters start
  li    a0, PAGE
  li    a1, 64
1:
  ld    a2, 0(a0)
  ld    a3, 16(a0)
  ld    a4, 32(a0)
  ld    a5, 48(a0)
  and   a5, a5, x0
  add   a0, a0, a5                     # it needs this line before it goes to the next one, so only the prefetcher runs ahead
  addi  a0, a0, 64
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  within 3, 40, 64
  within 4, 40, 64
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter4
  bltu  t0, t1, fail
  csrr  t1, mhpmcounter5
  add   t0, t0, t1
  csrr  t1, mhpmcounter6
  bne   t0, t1, fail
  exact 6, 64
  exact 7, 256
  next
  # two pages at once, their lines are reached by two loads of the same cycle: none is lost
  flush PAGE, 64
  flush PAGE + 4096, 64
  start 75, 76, 6, 85
  li    a0, PAGE + 2048
  li    a1, 64
1:
  ld    a2, -2048(a0)
  ld    a3, 2040(a0)
  and   a2, a2, x0
  and   a3, a3, x0
  add   a0, a0, a2
  add   a0, a0, a3
  addi  a0, a0, 64
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  within 3, 80, 128
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter4
  bltu  t0, t1, fail
  slli  t1, t1, 2
  slli  t2, t0, 1
  add   t0, t0, t2
  bltu  t1, t0, fail                   # at least three quarters are used
  next
  # 5: loads behind stores that cannot retire: a division stands before them
  la    a0, data
  li    a1, 12
  li    s2, 0
1:
  li    t1, 3
  li    t2, -1
  li    t3, 1
  bne   a1, t3, 2f                     # the last pass counts: the queue has learned what depends on what
  start 29, 8, 9
2:
  divu  t2, t2, t1
  divu  t2, t2, t1
  .irp  k, 0,8,16,24,32,40
  sd    a1, \k(a0)
  .endr
  .irp  k, 0,8,16,24,32,40
  ld    a3, \k(a0)
  .endr
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  exact 3, 6
  exact 4, 6
  exact 5, 6
  next
  # a load of more bytes than the store has: it waits until they are in the cache
  start 65, 64, 8
  li    a1, 10
1:
  sb    a1, 0(a0)
  ld    a3, 0(a0)
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  within 3, 5, 10000
  within 4, 5, 10000
  exact 5, 10
  next
  # two loads wait for the data of a store
  start 65, 8
  li    a1, 10
  li    t1, 3
1:
  divu  t2, a1, t1
  sd    t2, 0(a0)
  ld    a3, 0(a0)
  ld    a4, 0(a0)
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  within 3, 15, 10000                  # the first ones may come late from the instruction cache, when the data are there
  exact 4, 20
  next
  # the address of a store comes late, and the load behind it needs its data: too early once or more often, then it waits
  start 15, 66, 62
  li    a1, 10
  li    t1, 3
1:
  divu  t2, a0, t1
  and   t2, t2, x0
  add   t2, t2, a0
  sd    a1, 0(t2)
  ld    a3, 0(a0)
  bne   a3, a1, fail
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter4
  add   t0, t0, t1
  li    t1, 8
  bltu  t0, t1, fail
  within 5, 20, 10000
  next
  # eight loads of this kind that have never been executed: nothing tells that they depend on a store, so each comes too early
  start 15, 8, 9
  li    t1, 3
  .rept 8
  divu  t2, a0, t1
  and   t2, t2, x0
  add   t2, t2, a0
  sd    t1, 0(t2)
  ld    a3, 0(a0)
  bne   a3, t1, fail
  .endr
  stop
  within 3, 0, 8
  li    t0, 2                          # the second time some of them may be known
  bne   s6, t0, 1f
  within 3, 6, 8
1:
  exact 4, 8
  exact 5, 8
  next
  # plain calculations, at least 600 cycles: nothing waits for a store, a miss, a translation or a division, and the bus stands still, but
  # for a line or two of the program behind them
  .macro calm evs:vararg
  start \evs
  li    a1, 300
1:
  .rept 8
  add   a2, a2, a1
  .endr
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  .irp  n, 3,4,5,6,7,8,9,10
  within \n, 0, 300
  .endr
  next
  .endm
  calm  62, 64, 65, 66, 67, 34, 38, 73
  calm  63, 78, 80, 81, 82, 88, 89, 97
  # 6: accesses that are not cached
  li    a0, CMP
  li    a3, -1
  sd    a3, 0(a0)
  start 86, 91, 90, 77, 8, 9, 6
  .rept 20
  ld    a2, 0(a0)
  .endr
  .rept 20
  sd    a3, 0(a0)
  .endr
  stop
  exact 3, 20
  exact 4, 20
  exact 5, 20
  exact 6, 0
  exact 7, 20
  exact 8, 20
  exact 9, 0
  next
  # 7: traps, atomics, fences, CSR instructions
  la    a0, data
  start 12, 99, 108, 100, 101, 102, 103, 13
  .rept 5
  trapping 2, csrw 0xda0, x0           # the handler: csrr, csrw, mret
  .endr
  .rept 10
  amoadd.d a2, a3, (a0)
  .endr
  .rept 5
  lr.d  a2, (a0)
  sc.d  a2, a3, (a0)
  bnez  a2, fail
  sc.d  a2, a3, (a0)                   # the reservation has gone
  beqz  a2, fail
  .endr
  .rept 10
  fence
  .endr
  stop
  exact 3, 5
  exact 4, 0
  exact 5, 5
  exact 6, 25
  exact 7, 5
  exact 8, 11
  within 9, 10, 12
  exact 10, 0
  next
  la    a4, spare
  start 106, 107, 110, 105, 63, 27
  .rept 3
  sfence.vma
  .endr
  fence.i
  fence.i
  .insn i 0x0f, 2, x0, a4, 4           # cbo.zero
  .insn i 0x0f, 2, x0, a4, 0           # cbo.inval: nobody may read this line, Spike has no cache that loses the zeros
  fcvt.d.l fa0, a0
  fdiv.d fa1, fa0, fa0
  stop
  exact 3, 3
  exact 4, 2
  exact 5, 2
  within 6, 5, 20
  within 7, 4, 200
  exact 8, 2
  next
  # a fence that waits for a line counts in U mode, although M mode goes on meanwhile.  The counters 3 and 4 stand still in M and S mode
  flush AREA, STEP
  start 3 << 61 | 102, 3 << 61 | 9, 1 << 60 | 102, 1 << 60 | 9
  mode  0
  li    a0, AREA
  sd    x0, 8(a0)                      # not the pointer of the list
  fence
  machine
  stop
  exact 3, 1
  exact 4, 1
  exact 5, 1                           # that of stop
  exact 6, 0
  next
  # WFI: these cycles have no slots
  li    a0, CMP
  li    a1, MTIME
  li    t0, 0x80
  csrci mstatus, 8                     # the interrupt has to wait until it is wanted
  csrw  mie, t0
  start 104, 16, 1, 13, 109, 12, 17, 2
  ld    a2, 0(a1)
  addi  a2, a2, 200
  sd    a2, 0(a0)
  wfi
  li    a2, -1
  li    s1, 1 << 63 | 7
  li    s3, 0
  csrsi mstatus, 8                     # the interrupt is taken now
  settle
  csrci mstatus, 8
  stop
  beqz  s3, fail
  csrw  mie, x0
  within 3, 20, 1000000
  csrr  t0, mhpmcounter5
  csrr  t1, mhpmcounter3
  sub   t0, t0, t1
  mul   t0, t0, s11
  csrr  t1, mhpmcounter4
  bne   t0, t1, fail
  exact 6, 1
  within 7, 1, 100
  exact 8, 1
  next
  # 8: address translation in S mode.  64 pages for the first time, then again: more than the first-level TLB holds
  .macro pages op:vararg
  li    a0, VPAG
  li    a1, 64
  li    a2, 4096 + 64
.Lp\@:
  \op
  add   a0, a0, a2
  addi  a1, a1, -1
  bnez  a1, .Lp\@
  .endm
  la    t0, root
  srli  t0, t0, 12
  li    t1, 8 << 60
  or    t0, t0, t1
  csrw  satp, t0
  sfence.vma
  start 72, 70, 30, 7, 73, 71, 69, 68
  mode  1
  pages ld a3, 0(a0)
  machine
  stop
  within 3, 64, 66
  exact 4, 0
  exact 5, 64
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter8
  add   t0, t0, t1
  csrr  t1, mhpmcounter6
  bne   t0, t1, fail
  within 7, 64 * 6, 1000000
  within 8, 1, 4
  exact 10, 0
  next
  start 72, 70, 30, 7, 73, 71, 69, 68
  mode  1
  pages ld a3, 0(a0)
  machine
  stop
  within 3, 0, 2                       # the page of the program is a large one and only in the first level
  within 4, 32, 66
  within 5, 32, 64
  exact 10, 0
  next
  sfence.vma
  start 68, 72, 9
  mode  1
  pages sd x0, 8(a0)
  machine
  stop
  exact 3, 64
  within 4, 64, 66
  exact 5, 64
  next
  # 64 pages with a return in each
  sfence.vma
  start 71, 37, 38, 69, 7, 72
  mode  1
  pages jalr ra, 0(a0)
  machine
  stop
  within 3, 64, 140                    # that of the program goes from time to time
  within 4, 64, 300
  within 5, 64 * 6, 1000000
  next
  start 71, 37, 38, 69, 7, 72
  mode  1
  pages jalr ra, 0(a0)
  machine
  stop
  within 6, 32, 80
  next
  # page faults
  start 99, 12, 108
  mode  1
  li    a0, VPAG + 500 * 4096
  .rept 3
  trapping 13, ld a3, 0(a0)
  .endr
  .rept 2
  trapping 15, sd a3, 0(a0)
  .endr
  machine
  stop
  exact 3, 5
  exact 4, 6                           # and the ecall
  exact 5, 7                           # and the ways to S mode and back
  # An event counts in the mode of its instruction, also if the last ones retire together and a trap follows at once.  Counters in pairs: one does not
  # count in M mode, the other only in M mode.  A new translation for each store, and divisions that let nothing retire before all of them are ready
  .macro modes op:vararg
  mode  1
  li    a5, -1
  li    a6, 3
  .rept 12
  divu  a5, a5, a6
  .endr
  .rept 8
  \op
  .endr
  machine
  .endm
  li    t0, 1 << 7
  csrs  0x30a, t0                      # menvcfg.CBZE: cbo.zero in S mode
  la    a4, spare
  li    a0, VPAG + 300 * 4096
  li    a2, 4096 + 64
  start (1<<62)|102, (3<<60)|102, (1<<62)|110, (3<<60)|110, (1<<62)|68, (3<<60)|68
  modes fence
  modes .insn i 0x0f, 2, x0, a4, 4     # cbo.zero
  modes sd a5, 8(a0); add a0, a0, a2
  stop
  exact 3, 8
  exact 4, 1                           # the one of stop
  exact 5, 8
  exact 6, 0
  exact 7, 8
  exact 8, 0
  csrw  satp, x0
  sfence.vma
  next
  # 9: what the dispatch waits for.  Each program begins with a chain of divisions, so nothing behind them can retire, and has more of one kind of
  # instructions than there is room for.  It runs four times: before the last one its instructions have to be in the cache, and its branches have to be
  # predicted right, also those that the direction tables call taken after reset
  .macro waits prog, evs:vararg
  .rept 3
  jal   ra, \prog
  .endr
  start \evs
  jal   ra, \prog
  stop
  .endm
  .macro only c, others:vararg         # this counter and none of the others: 20 cycles and an eighth of this one at most
  within \c, 50, 1000
  srli  t4, t5, 3
  addi  t4, t4, 20
  .irp  o, \others
  csrr  t5, 0xB00 + \o
  bltu  t4, t5, fail
  .endr
  next
  .endm
  waits f_rob, 54, 58, 59, 60, 61, 55, 56, 57
  only  3, 4,5,6,7,8,9,10
  waits f_lq, 54, 58, 59, 60, 61, 55, 56, 57
  only  4, 3,5,6,7,8,10                # not 9: with 4 issues a group has more loads than the memory queue takes in a cycle
  waits f_sq, 54, 58, 59, 60, 61, 55, 56, 57
  only  5, 3,4,6,7,8,10
  waits f_snap, 54, 58, 59, 60, 61, 55, 56, 57
  only  7, 3,4,5,6,8,9,10
  waits f_iqi, 54, 58, 59, 60, 61, 55, 56, 57
  only  8, 3,4,5,6,7,9,10
  waits f_iqm, 54, 58, 59, 60, 61, 55, 56, 57
  only  9, 3,4,5,6,7,8,10
  waits f_iqf, 54, 58, 59, 60, 61, 55, 56, 57
  only  10, 3,4,5,6,7,8,9
  waits f_iqf, 57, 11, 10, 36
  within 4, 50, 1000
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter4
  bltu  t1, t0, fail                   # an instruction waits in all cycles in which its queue is full
  within 5, 0, 100                     # the front end has delivered the next ones
  next
  waits f_reg, 54, 58, 59, 60, 61, 11, 36, 19
  li    t0, 4
  bne   s11, t0, 1f                    # with 1 and 2 issues the reorder buffer is full at the same time
  within 6, 50, 1000
  within 3, 0, 20
1:
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter6
  add   t0, t0, t1
  li    t1, 50
  bltu  t0, t1, fail
  within 9, 50, 1000                   # the fetch waits for room as well
  next
  # branches side by side: the front end delivers them all, but there are checkpoints for one of them in a cycle, with 4 issues for two
  waits f_br, 16, 18, 61, 19
  csrr  t0, mhpmcounter3
  csrr  t1, mhpmcounter4
  slli  t1, t1, 3
  bltu  t0, t1, fail                   # at most one slot of 8
  li    t0, 1
  beq   s11, t0, 1f
  within 5, 300, 3000
1:
  next
  # an unfinished load is the oldest instruction most of the time; then nothing is there most of the time
  flush AREA, STEP
  start 98, 97, 10, 1, 96, 14
  jal   ra, chase
  stop
  most  3, 6
  most  7, 6
  most  6, 4                           # at least half of the time there is something
  within 8, 1, 1000
  next
  fence.i
  start 98, 97, 10, 1, 96, 35, 34, 39
  jal   ra, cold
  stop
  within 3, 0, 20
  most  4, 6
  most  5, 6
  most  7, 6
  within 8, 1, 100000
  csrr  t0, mhpmcounter8
  csrr  t1, mhpmcounter9
  bltu  t1, t0, fail
  within 10, 16, 200
  next
  # lines of the data cache are written back while others are read: the store buffer is full
  fence.i                              # no other line is dirty
  start 78, 77, 6
  li    a0, PAGE
  li    a1, WBLN
1:
  sd    x0, 0(a0)
  addi  a0, a0, 64
  addi  a1, a1, -1
  bnez  a1, 1b
  stop
  within 3, 50, 1000000
  within 4, WBLN / 2, WBLN - 200
  within 5, 1, WBLN
  csrr  s8, mhpmcounter4
  next
  # the lines that are still in the cache: fence.i writes them back as fast as the bus takes them, so the evict buffers are full
  start 82, 77, 3
  fence.i
  stop
  within 3, 100, 1000000
  csrr  t5, mhpmcounter4               # every line once, earlier or now
  add   t5, t5, s8
  li    t6, WBLN
  bne   t5, t6, fail
  next
  addi  s6, s6, -1
  bnez  s6, again
  # nothing is left behind
  .irp  n, 3,4,5,6,7,8,9,10
  csrw  mhpmevent\n, x0
  .endr

  li    gp, 1
fail:
  la    t0, tohost
2:
  sd    gp, 0(t0)
  j     2b

  .balign 64
divs:                                  # 100 divisions, each waits for the one before
  li    a0, -1
  li    a1, 3
  li    a2, 100
1:
  divu  a3, a0, a1
  and   a3, a3, x0
  add   a0, a0, a3
  addi  a2, a2, -1
  bnez  a2, 1b
  ret
  .macro chain                         # 8 divisions, each waits for the one before.  a2: a line in the cache
  li    a2, AREA
  li    a0, -1
  li    a1, 3
  .rept 8
  divu  a0, a0, a1
  .endr
  .endm
f_rob:                                 # need only an entry of the reorder buffer
  chain
  .rept 160
  nop
  .endr
  ret
f_reg:                                 # ... and a register
  chain
  .rept 160
  li    a4, 1
  .endr
  ret
f_lq:
  chain
  .rept 48
  ld    a3, 0(a2)
  .endr
  ret
f_sq:
  chain
  .rept 32
  sd    x0, 8(a2)
  .endr
  ret
f_snap:                                # a checkpoint is free when its branch and all before it have been executed
  chain
  bne   a0, a0, 1f                     # waits for the last division
  .rept 40
  bne   x0, x0, 1f
  .endr
1:
  ret
f_iqi:                                 # these wait for the last division: in the integer queues
  chain
  .rept 64
  add   a4, a0, a1
  .endr
  ret
f_iqm:                                 # ... in the memory queue
  chain
  and   a0, a0, x0
  add   a2, a2, a0
  .rept 40
  ld    a3, 0(a2)
  .endr
  ret
f_iqf:                                 # ... in the FP queue
  chain
  fcvt.d.l fa0, a0
  .rept 24
  fadd.d fa1, fa0, fa0
  .endr
  ret
f_br:
  li    a2, 40
1:
  .rept 63
  bne   x0, x0, 2f
  .endr
  addi  a2, a2, -1
  bnez  a2, 1b
2:
  ret
chase:                                 # the list: each load waits for the one before
  li    a0, AREA
  .rept 63
  ld    a0, 0(a0)
  .endr
  ret
rnd:                                   # 200 branches that nobody can predict
  mv    a0, s7
  li    a1, 200
1:
  slli  a2, a0, 13
  xor   a0, a0, a2
  srli  a2, a0, 7
  xor   a0, a0, a2
  slli  a2, a0, 17
  xor   a0, a0, a2
  slli  a2, a0, 30
  bltz  a2, 2f
  addi  a3, a3, 1
2:
  addi  a1, a1, -1
  bnez  a1, 1b
  mv    s7, a0
  ret

  .balign 4
trap:                                  # s1: 0: any ecall, back to M mode at s4; negative: this interrupt; else this exception, on at s4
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
  csrr  t5, mcause
  bne   t5, s1, fail
  li    s3, 1
  sd    a2, 0(a0)                      # mtimecmp
1:
  csrr  t5, mip
  andi  t5, t5, 0x80
  bnez  t5, 1b
  mret

  .text
  .balign 64
cold:                                  # 64 jumps, each to the third line behind it
  .rept 64
  j     1f
  .balign 64
  .space 128
1:
  .endr
  ret

  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 64
data:   .dword 1, 2, 3, 4, 5, 6, 7, 8
spare:  .space 64
  .bss
  .balign 4096
root:   .space 4096
l1:     .space 4096
l0:     .space 4096
