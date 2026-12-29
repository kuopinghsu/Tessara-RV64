#!/usr/bin/env python3
"""Random cache-block operations (Zicbom, Zicboz) mixed with stores, loads, atomics and copies by a DMA device behind the cache, in M mode
or in S mode with Sv39, with timer interrupts.  usage: gen_cbo.py SEED

The program does what a driver has to do, and no more: it keeps for every line whether the cache may have newer data (dirty),
whether it may have older data (stale), or whether an invalidate has dropped stores (lost).  Then every load has only one right
value, and Spike, which has no cache, can follow.  Loads on wrong paths go to any line at any time."""
import random, sys
seed = int(sys.argv[1]); R = random.Random(seed); out = []; n = [0]
S = R.random() < .5
FL = S and R.random() < .4                      # menvcfg: an invalidate of S mode is a flush
SETS = R.choice([1, 4, 8])
PAGES = random.Random(seed + 2000000).choice([8, 16, 32])      # more pages than ways, for a cache with 4, 8 or 16 of them: evictions
NL = PAGES * SETS
# in some programs up to four lines of a set lie 16 MiB apart: they have to share one way of the cache (see docs/architecture.md)
FAR = random.Random(seed + 1000000).random() < .4
BASE = [(p % 4 << 24) + p // 4 * 4096 if FAR else p * 4096 for p in range(PAGES)]
dirty, stale, lost = set(range(NL)), set(), set()
def E(s): out.append("    " + s)
XR = ["x%d" % i for i in range(10, 26)]
x = lambda: R.choice(XR)
def lab(): n[0] += 1; return "L%d" % n[0]
def addr(l, reg="x29"):                         # line number: page and set
    E("li %s, %d" % (reg, BASE[l // SETS] + (l % SETS) * 64)); E("add %s, %s, x7" % (reg, reg)); return reg
def usable(): return [l for l in range(NL) if l not in stale and l not in lost]
LD = {1: ["lb", "lbu"], 2: ["lh", "lhu"], 4: ["lw", "lwu"], 8: ["ld", "ld"]}
ST = {1: "sb", 2: "sh", 4: "sw", 8: "sd"}
off = lambda s: R.randrange(0, 64) & -s
def slow(): E("%s x28, %s, %s" % (R.choice(["div", "mul", "remu"]), x(), x()))
def cbo(op, l):
    addr(l)
    if R.random() < .3: slow(); E("and x28, x28, x0"); E("add x29, x29, x28")            # late address
    if op == "zero" and R.random() < .4: wrong([l])                                      # a wrong path has just asked for this line
    if R.random() < .3: E("addi x29, x29, %d" % R.randrange(64))
    E("cbo.%s (x29)" % op)
    if op == "zero": dirty.add(l); stale.discard(l); lost.discard(l)     # all of the line is new
    elif op == "clean": dirty.discard(l)
    elif op == "flush" or l not in dirty: dirty.discard(l); stale.discard(l)
    else: dirty.discard(l); lost.add(l)         # the stores are gone, or not if they were written back before
def wrong(pref=()):                             # the return address is not the one the predictor has; loads of these lines, or of any
    f, t = lab(), lab()
    E("jal x1, %s" % f)
    for _ in range(R.randrange(1, 6)):          # never executed
        l = R.randrange(NL); E("ld %s, %d(x30)" % (x(), (l // SETS) * 4096 % 2048 + (l % SETS) * 64) if R.random() < .3 else "ld %s, 0(x31)" % x())
        if R.random() < .3: E("sd %s, 8(x31)" % x())
        if R.random() < .3: E("cbo.%s (x31)" % R.choice(["inval", "clean", "flush", "zero"]))
    E("j %s" % t)
    out.append(f + ":"); addr(R.choice(pref) if pref and R.random() < .7 else R.randrange(NL), "x31"); E("la x30, pool"); slow(); E("and x28, x28, x0")
    E("la x1, %s" % t); E("add x1, x1, x28"); E("ret"); out.append(t + ":")
def dma():
    k = R.choice([1, 1, 2, 3, 4]); k = min(k, SETS)
    p, q = R.sample(range(PAGES), 2); a, b = R.randrange(0, SETS - k + 1), R.randrange(0, SETS - k + 1)
    src, dst = [p * SETS + a + i for i in range(k)], [q * SETS + b + i for i in range(k)]
    if any(l in lost for l in src): return      # nobody knows what is in there
    def regs(): addr(src[0]); E("sd x29, 0(x5)"); addr(dst[0]); E("sd x29, 8(x5)")
    early = R.random() < .6                     # then only the fence is between the last cache operation and the start
    if early: regs()
    def clean():
        for l in src:
            if l in dirty:
                if R.random() < .4:             # the line may be on its way out already
                    addr(l); E("sb %s, %d(x29)" % (x(), R.randrange(64)))  if l in usable() else None
                    for o in [o for o in usable() if o % SETS == l % SETS and o != l]: addr(o); E("lw %s, %d(x29)" % (x(), off(4)))
                cbo(R.choice(["clean", "clean", "flush"]), l)
            if R.random() < .2: wrong()
    def drop():
        for l in dst:
            if l in dirty: cbo(R.choice(["inval", "inval", "flush", "clean"]), l)
    for f in R.choice([(clean, drop), (drop, clean)]): f()
    if not early: regs()
    if R.random() < .4: wrong(dst)
    E("li x29, %d" % (64 * k))
    E(R.choice(["fence", "fence w, o", "fence rw, rw\n    fence ow, ow"])); E("sd x29, 16(x5)")
    if R.random() < .3: wrong(dst)
    E("fence" if R.random() < .7 else "ld %s, 16(x5)\n    fence i, rw\n    fence" % x())
    for l in dst: lost.discard(l); stale.add(l)
    if R.random() < .5: l = R.choice(dst); cbo(R.choice(["inval", "flush"]), l); addr(l); E("ld %s, %d(x29)" % (x(), off(8)))
def op():
    k = R.random(); s = R.choice([1, 2, 4, 8]); u = usable()
    if k < .20 and u: addr(R.choice(u)); E("%s %s, %d(x29)" % (R.choice(LD[s]), x(), off(s)))
    elif k < .42 and u: l = R.choice(u); addr(l); E("%s %s, %d(x29)" % (ST[s], x(), off(s))); dirty.add(l)
    elif k < .46 and u: l = R.choice(u); addr(l); E("addi x29, x29, %d" % off(8)); E("%s %s, %s, (x29)" % (R.choice(["amoadd.d", "amoswap.w", "amomaxu.d"]), x(), x())); dirty.add(l)
    elif k < .48 and u: l = R.choice(u); addr(l); E("lr.d %s, (x29)" % x()); E("sc.d %s, %s, (x29)" % (x(), x())); dirty.add(l)
    elif k < .62:                               # a line, whatever its state allows
        l = R.randrange(NL)
        if l in lost: return
        cbo(R.choice(["clean", "flush"] if l in dirty else ["clean", "flush", "inval", "inval"]), l)
    elif k < .66: cbo("zero", R.randrange(NL))
    elif k < .72 and stale: cbo(R.choice(["inval", "inval", "flush"]), R.choice(sorted(stale)))
    elif k < .82: dma()
    elif k < .90: wrong()
    elif k < .92: E(R.choice(["fence", "fence r, w", "fence.i", "sfence.vma"] ))
    elif k < .93: E("cbo.%s (x5)" % R.choice(["inval", "clean", "flush", "zero"]))        # a device: cbo.zero faults
    elif k < .95: E("li x29, 3 << 30"); E("cbo.%s (x29)" % R.choice(["inval", "clean", "flush", "zero"]))     # fault
    else: E("%s %s, %s, %s" % (R.choice(["add", "xor", "mul", "sub"]), x(), x(), x()))
def settle():                                   # as at the beginning of the loop: no line stale or lost
    for l in sorted(lost):
        a = [k for k in range(NL) if k not in lost and k // SETS != l // SETS]; s = R.choice(a)
        if s in dirty: cbo("clean", s)
        addr(s); E("sd x29, 0(x5)"); addr(l); E("sd x29, 8(x5)"); E("li x29, 64"); E("fence"); E("sd x29, 16(x5)"); E("fence"); stale.add(l)
    lost.clear()
    for l in sorted(stale): cbo(R.choice(["inval", "flush"]), l)
E("li x9, %d" % R.randrange(3, 8)); out.append("loop:")
for _ in range(R.randrange(60, 200)): op()
settle()
E("addi x9, x9, -1"); E("beqz x9, 1f"); E("la x29, loop"); E("jr x29"); out.append("1:")
for l in range(NL):                             # everything, for the comparison
    addr(l)
    for o in range(0, 64, 8): E("ld %s, %d(x29)" % (x(), o))
E("fence"); E("li x17, 93"); E("ecall")
body = "\n".join(out); tick = R.choice([20, 40, 100])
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
  li   t0, (1 << 63) | 0x%x
  csrw menvcfg, t0
  la   sp, save
  csrw mscratch, sp
  # Sv39: identity gigapages 0, 2; page 3 not mapped
  la   t0, root
  li   t1, 0xc7
  sd   t1, 0(t0)
  li   t1, (0x80000000 >> 2) | 0xcf
  sd   t1, 16(t0)
  srli t0, t0, 12
  li   t1, 8 << 60
  or   t0, t0, t1
  csrw satp, t0
  sfence.vma
  csrr t0, time
  addi t0, t0, %d
  csrw stimecmp, t0
  li   t0, 0x20
  csrw mie, t0
  .irp r, 10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28
  li   x\\r, 0x123456789abcdef * (\\r + 3)
  .endr
  li   x5, 0x10001000
  la   x7, pool
  li   x29, 0x1800
  csrc mstatus, x29
  li   x29, %s
  csrs mstatus, x29
  la   x29, main
  csrw mepc, x29
  mret
main:
%s
9: j 9b
  .balign 4
trap:
  csrrw sp, mscratch, sp
  sd   t0, 0(sp)
  sd   t1, 8(sp)
  csrr t0, mcause
  bltz t0, irq
  csrr t1, mtval
  li   t1, 9
  beq  t0, t1, 2f
  li   t1, 11
  beq  t0, t1, 2f
  csrr t0, mepc
  addi t0, t0, 4
  csrw mepc, t0
  j    3f
2:
  li   t0, 93
  bne  x17, t0, 3f
  la   t0, tohost
  li   t1, 1
  sd   t1, 0(t0)
9: j   9b
irq:
  csrr t0, time
  addi t0, t0, %d
  csrw stimecmp, t0
3:
  ld   t0, 0(sp)
  ld   t1, 8(sp)
  csrrw sp, mscratch, sp
  mret
  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
  .data
  .align 12
root: .fill 512, 8, 0
save: .fill 512, 8, 0
pool:
  .set v, 0x0123456789abcdef
  .rept %d
  .dword v
  .set v, v * 5 + 0x3039
  .endr
""" % (0xd0 if FL else 0xf0, tick, "1 << 11" if S else "3 << 11", body, tick, PAGES * 512))
