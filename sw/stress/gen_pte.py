#!/usr/bin/env python3
"""page table entries change all the time, with walks in flight (wrong paths, other pages) when sfence.vma runs.  usage: gen_pte.py SEED

Some pages are not cached (Svpbmt): their physical pages are never mapped in another way, so that a load has only one right value.
16 pages are now and then one page of 64 KiB (Svnapot).  cbo.zero clears a line of the table: 8 entries at once, and lines of the pages
that are not cached."""
import random, sys
R = random.Random(int(sys.argv[1])); out = []; n = [0]
def E(s): out.append("  " + s)
NP = 24                       # virtual pages, more than one set of the caches; tables for them in one page
def lab(): n[0] += 1; return "L%d" % n[0]
XR = ["x%d" % i for i in range(12, 28)]
NCV = list(range(32, 38)); NAP = list(range(48, 64))          # virtual pages that are not cached; that can be one page
def page(): return R.choice(NCV if R.random() < .15 else NAP) if R.random() < .3 else R.randrange(NP)
def never(i):                 # the same, but a branch or a jump always goes past them: only a wrong path may use the old entry.  The predictor may be
    E("lbu x29, %d(x7)" % (R.randrange(0, 32) * 64)); t = lab()                      # right about a new branch, but not about a new jump
    if R.random() < .5: E("beqz x29, %s" % t)
    else: E("la x28, %s" % t); E("add x28, x28, x29"); E("jr x28")
    for _ in range(R.randrange(1, 4)): access(i if R.random() < .7 else page(), True)
    out.append(t + ":")
def nap():                    # new entries for all 16: 64 KiB somewhere, or single pages in any order
    b = R.choice([0x80440000, 0x80450000]); bits = R.choice([0xcf, 0xcf, 0xc7, 0xc3, 0x47, 0x00])
    if R.random() < .5: e = [1 << 63 | (b + 0x8000) >> 2 | bits] * 16
    else:
        p = list(range(16)); (R.shuffle(p) if R.random() < .6 else None); e = [(b + 4096 * k) >> 2 | (bits if R.random() < .8 else 0xc7) for k in p]
    for k, v in enumerate(e):
        if k == 0 or v != e[k - 1]: E("li x30, %d" % v)
        E("sd x30, %d(x8)" % ((NAP[0] + k) * 8))
        if R.random() < .05: never(R.choice(NAP))
    if R.random() < .4: never(R.choice(NAP))
    E("sfence.vma")
    for _ in range(R.randrange(1, 5)): access(R.choice(NAP), R.random() < .6)
def zero():                   # the entries of 8 pages are gone; most of them get new ones
    l = R.randrange(NP // 8); E("li x30, %d" % (0x80102000 + l * 64 + R.randrange(64)))
    for _ in range(R.randrange(0, 3)): access(8 * l + R.randrange(8), R.random() < .6)
    E("cbo.zero (x30)")
    if R.random() < .35: never(8 * l + R.randrange(8))
    for i in R.sample(range(8 * l, 8 * l + 8), R.choice([0, 5, 6, 7, 8])):
        E("li x30, %d" % (((0x80400000 + R.randrange(NP) * 4096) >> 2) | R.choice([0xc7, 0xc7, 0xcf, 0xc3, 0x47]))); E("sd x30, %d(x8)" % (i * 8))
    if R.random() < .35: never(8 * l + R.randrange(8))
    E("sfence.vma")
    for _ in range(R.randrange(1, 5)): access(8 * l + R.randrange(8), R.random() < .6)
x = lambda: R.choice(XR)
def slow():
    E("div x29, x10, x11"); 
    if R.random() < .5: E("mul x29, x29, x11"); E("div x29, x29, x11")
cur = [i for i in range(NP)]; lvl = [0] * NP
def va(i): return "%d(x%d)" % ((i % 1) * 8 + R.randrange(0, 8) * 8, 0)
def access(i, ld=True):
    E("li x30, %d" % (0x40000000 + i * 4096 + R.randrange(0, 4) * 64 + 0))
    if not ld and i in NCV and R.random() < .3: E("cbo.zero (x30)"); return
    if ld: E("%s %s, %d(x30)" % (R.choice(["ld", "lw", "lbu"]), x(), R.randrange(0, 4) * 8))
    else: E("%s %s, %d(x30)" % (R.choice(["sd", "sw", "sb"]), x(), R.randrange(0, 4) * 8))
def wrong(i):                 # accesses behind a branch that is resolved late
    t = lab(); slow(); E("%s x29, %s" % (R.choice(["beqz", "bnez"]), t))
    for _ in range(R.randrange(1, 4)): access(i if R.random() < .6 else page(), R.random() < .7)
    out.append(t + ":")
for _ in range(R.randrange(120, 220)):
    k = R.random()
    if k < .03: nap()
    elif k < .06: zero()
    elif k < .55:
        i = R.choice(NCV) if R.random() < .15 else R.randrange(NP)
        for _ in range(R.randrange(0, 3)): access(page(), R.random() < .6)
        # new entry: other page, or not valid, or no rights
        p = R.choice(NCV) if i in NCV else R.randrange(NP); bits = R.choice([0xc7, 0xc7, 0xc7, 0xc3, 0x47, 0x87, 0x00, 0xc9, 0xc5, 0xcf])
        if i in NCV: bits |= R.choice([1, 1, 2, 3 if R.random() < .3 else 1]) << 61           # 3 faults
        E("li x30, %d" % (((0x80400000 + p * 4096) >> 2) | bits)); E("sd x30, %d(x8)" % (i * 8))
        if R.random() < .35: never(i)
        if R.random() < .35:  # the same in parts (Svinval), for more than one page: the old entries may be used until sfence.inval.ir
            E("sfence.w.inval")
            for j in {i, *(page() for _ in range(R.randrange(0, 4)))}: E("li x30, %d" % (0x40000000 + j * 4096)); E("sinval.vma x30, x0")
            E("sfence.inval.ir")
        else: E(R.choice(["sfence.vma", "sfence.vma", "li x30, %d\n  sfence.vma x30" % (0x40000000 + i * 4096)]))
        access(i, R.random() < .6)
        if R.random() < .5: access(i, R.random() < .6)
    elif k < .7: wrong(page())
    elif k < .8: E("fence")
    elif k < .85:
        E("li x30, %d" % (0x40000000 + R.randrange(NP) * 4096)); E("%s %s, %s, (x30)" % (R.choice(["amoadd.d", "amoswap.w", "amomaxu.d"]), x(), x()))
    else: access(page(), R.random() < .6)
print("""  .option norelax
  .option norvc
  .option arch, +zicbom, +zicboz
  .globl _start
  .text
_start:
  la   t0, trap
  csrw mtvec, t0
  li   t0, 0x1f
  csrw pmpcfg0, t0
  li   t0, -1
  csrw pmpaddr0, t0
  li   t0, 1 << 62         # PBMTE
  csrw menvcfg, t0
  li   s0, 0x80102000
  li   t0, 0x80100000
  li   t1, (0x80000000 >> 2) | 0xcf
  sd   t1, 16(t0)
  li   t1, (0x80101000 >> 2) | 1
  sd   t1, 8(t0)
  li   t0, 0x80101000
  li   t1, (0x80102000 >> 2) | 1
  sd   t1, 0(t0)
  li   t2, 0
1: li  t0, 0x80400000 >> 12
  add  t0, t0, t2
  slli t1, t0, 10
  ori  t1, t1, 0xc7
  slli t3, t2, 3
  add  t3, t3, s0
  sd   t1, 0(t3)
  slli t0, t0, 12
  .irp o, 0,8,16,24,64,72,80,88,128,136,144,152,192,200,208,216
  addi t4, t0, \\o
  sd   t4, 0(t4)
  .endr
  li   t4, 32              # pages that are not cached: gone from the cache
  blt  t2, t4, 2f
  li   t4, 38
  bge  t2, t4, 2f
  li   t4, 1 << 61
  or   t1, t1, t4
  sd   t1, 0(t3)
  .irp o, 0,64,128,192
  addi t4, t0, \\o
  cbo.flush (t4)
  .endr
2:
  addi t2, t2, 1
  li   t0, %d
  blt  t2, t0, 1b
  li   t0, (8 << 60) | 0x80100
  csrw satp, t0
  sfence.vma
  li   x7, 0x80500000
  li   x9, 6
  li   t0, 0x1800
  csrc mstatus, t0
  li   t0, 0x20800
  csrs mstatus, t0
  .irp r, 12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27
  li   x\\r, 0x123456789abcdef * (\\r + 3)
  .endr
  li   x10, 1000
  li   x11, 7
loop:
%s
  addi x9, x9, -1
  beqz x9, 1f
  la   x29, loop
  jr   x29
1: li  t0, 0x20000
  csrc mstatus, t0
  fence
  li   t0, 1
  la   t1, tohost
  sd   t0, 0(t1)
9: j 9b
  .balign 4
trap:
  csrr x29, mepc
  addi x29, x29, 4
  csrw mepc, x29
  li   x29, 0x20800
  csrs mstatus, x29
  li   x29, 0x1000
  csrc mstatus, x29
  jr_:
  csrr x29, mepc
  jr   x29
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
""" % (96, "\n".join(out)))
