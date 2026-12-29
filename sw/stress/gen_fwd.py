#!/usr/bin/env python3
"""Random programs in which most of the data go through the memory.  usage: gen_fwd.py SEED > test.S

The surroundings are those of gen.py: S or U mode behind Sv39, page faults, timer interrupts, protection.  The program itself
works on a few places with loads and stores of all sizes, integer and FP:
  loops in which a load needs the bytes of a store of the same round or of the round before
  bytes from one store, from several stores, and from stores and the cache
  data and addresses of stores that come early or late: from the ALU, the multiplier, the divider, the FPU, a load, a load that waits itself
  branches that no predictor can know, with stores to these places on the wrong path, before loads of the same places
  two virtual addresses of one physical page (x3 and x4), and pages that only look alike in the lower bits (x2)
  atomics, cbo.zero, fences and devices between them
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen
from gen import E, L, R, f, out, x

gen.HEAVY = False
gen.XR.remove("x27")                          # random numbers for the branches
other = gen.op                                # the mixture of gen.py
SPOT = [R.randrange(-32, 32) * 8 for _ in range(R.choice([1, 2, 3, 6]))]
SYN = R.random() < 0.7                        # x3 and x4 point to the same page
MIX = R.random() * 0.3                        # part of other instructions
LATE = R.random() * 0.6                       # part of the addresses that come late
last = ["x5"]                                 # the register with the newest result


def rnd():
    E("slli x29, x27, %d" % R.choice([13, 11, 21]))
    E("xor x27, x27, x29")
    E("srli x29, x27, %d" % R.choice([7, 9]))
    E("xor x27, x27, x29")


def base():
    return R.choice(["x3", "x3", "x3", "x4", "x4", "x2"])


def access(a):
    """a load, a store and the offset of an access that overlaps the 8 bytes at a (or almost)"""
    z = R.choice([1, 2, 4, 8, 8])
    ld = R.choice({1: ["lb", "lbu"], 2: ["lh", "lhu"], 4: ["lw", "lwu"], 8: ["ld"]}[z])
    return ld, {1: "sb", 2: "sh", 4: "sw", 8: "sd"}[z], a + (R.randrange(0, 8) & -z) + (8 if R.random() < 0.15 else 0)


def slow(d, a):
    """d gets a value that depends on a, some cycles later"""
    E(R.choice(["mul %s, %s, x26", "mulh %s, %s, x25", "div %s, %s, x24", "remw %s, %s, x23", "xor %s, %s, x22"]) % (d, a))


def where(z, a):
    """address operand for z bytes at offset a, sometimes known late"""
    b = base()
    if R.random() >= LATE:
        return "%d(%s)" % (a, b)
    slow("x29", R.choice([last[0], x()]))
    E("and x29, x29, x0")
    for _ in range(R.choice([0, 0, 0, 1, 2, 5])):
        E("addi x29, x29, 0")
    E("add x29, x29, " + b)
    return "%d(x29)" % a


def work():
    """something with the newest result"""
    d, k = x(), R.random()
    if k < 0.6:
        E(R.choice(["addi %s, %s, 1", "addiw %s, %s, -3", "xori %s, %s, 85", "slli %s, %s, 1", "rev8 %s, %s"]) % (d, last[0]))
    elif k < 0.8:
        E("%s %s, %s, %s" % (R.choice(["add", "xor", "sub", "sh1add", "rol"]), d, last[0], x()))
    else:
        slow(d, last[0])
    last[0] = d


def store(a):
    _, st, o = access(a)
    k = R.random()
    if k < 0.14:
        z = R.choice([2, 4, 4, 8, 8])
        r = f()
        if R.random() < 0.5:
            E(R.choice(["fadd.d %s, %s, %s", "fmul.s %s, %s, %s", "fsgnj.d %s, %s, %s", "fdiv.s %s, %s, %s"]) % (r, f(), f()))
        E("fs%s %s, %s" % ({2: "h", 4: "w", 8: "d"}[z], r, where(z, o & -z)))
        return
    if R.random() < 0.3:
        work()
    r = last[0] if R.random() < 0.75 else R.choice([x(), "x0"])
    E("%s %s, %s" % (st, r, where(8, o)))


def load(a):
    ld, _, o = access(a)
    if R.random() < 0.14:
        z = R.choice([2, 4, 4, 8, 8])
        r = f()
        E("fl%s %s, %s" % ({2: "h", 4: "w", 8: "d"}[z], r, where(z, o & -z)))
        if R.random() < 0.5:
            d = x()
            E("fmv.x.d %s, %s" % (d, r))      # also the bits above a number of 16 or 32 bits: all ones
            last[0] = d
        return
    d = x()
    E("%s %s, %s" % (ld, d, where(8, o)))
    last[0] = d


def branch(depth):
    """a branch that depends on a random number, stores on its wrong path and loads behind it"""
    t, e = L(), L()
    a = R.choice(SPOT)
    if R.random() < 0.5:
        store(a)
    E("bexti x29, x27, %d" % R.randrange(20))
    if R.random() < 0.5:
        E("mul x29, x29, x27" if R.random() < 0.7 else "divu x29, x29, x26")
    E("%s x29, %s" % (R.choice(["beqz", "bnez"]), t))
    for _ in range(R.randrange(1, 5)):
        R.choice([store, store, load])(R.choice([a, a, R.choice(SPOT)]))
    if R.random() < 0.5:
        E("j " + e)
        out.append(t + ":")
        for _ in range(R.randrange(1, 4)):
            R.choice([store, load])(a)
        out.append(e + ":")
    else:
        out.append(t + ":")
    for _ in range(R.randrange(1, 4)):
        load(a)
    if R.random() < 0.5:
        rnd()


def exact():
    """a chain through the memory with one size and one place"""
    z, st, ld = R.choice([(1, "sb", "lbu"), (2, "sh", "lh"), (4, "sw", "lw"), (8, "sd", "ld"), (8, "sd", "ld")])
    a = R.choice(SPOT) + R.randrange(0, 8 // z) * z
    b, c = base(), base()
    for _ in range(R.randrange(1, 4)):
        work()
        E("%s %s, %d(%s)" % (st, last[0], a, b))
        for _ in range(R.choice([0, 0, 1, 3])):
            E("%s %s, %d(%s)" % (R.choice(["sb", "sw"]), x(), a + R.choice([8, 16, -8]), b))
        d = x()
        E("%s %s, %d(%s)" % (ld, d, a, c))
        last[0] = d


def parts():
    """small stores and a large load over them, or the other way round"""
    a = R.choice(SPOT)
    b = base()
    z = R.choice([1, 2, 4])
    for o in R.sample(range(0, 8, z), R.randrange(1, 8 // z + 1)):
        E("%s %s, %d(%s)" % ({1: "sb", 2: "sh", 4: "sw"}[z], x(), a + o, b))
    d = x()
    E("%s %s, %d(%s)" % (R.choice(["ld", "ld", "lw", "lwu"]), d, a, base()))
    last[0] = d
    if R.random() < 0.5:
        E("sd %s, %d(%s)" % (d, a, b))
        E("%s %s, %d(%s)" % (R.choice(["lb", "lbu"]), x(), a + R.randrange(8), b))


def frame():
    """registers saved and restored"""
    n, b, a = R.randrange(2, 7), base(), R.choice(SPOT)
    r = [x() for _ in range(n)]
    for i in range(n):
        E("sd %s, %d(%s)" % (r[i], a + 8 * i, b))
    for _ in range(R.randrange(0, 6)):
        work()
    for i in range(n):
        E("ld %s, %d(%s)" % (r[i], a + 8 * i, b))


def special():
    k, a, b = R.random(), R.choice(SPOT), base()
    if k < 0.35:
        E("addi x29, %s, %d" % (b, a))
        E("%s%s %s, %s, (x29)" % (R.choice(gen.AMO), R.choice([".w", ".d"]), x(), last[0]))
    elif k < 0.55:
        E("addi x29, %s, %d" % (b, a))
        E("lr.d %s, (x29)" % x())
        if R.random() < 0.3:
            store(a)
            E("addi x29, %s, %d" % (b, a))
        E("sc.d %s, %s, (x29)" % (x(), last[0]))
    elif k < 0.75:
        store(a)
        E("addi x29, %s, %d" % (b, a))
        E("cbo.%s (x29)" % R.choice(["zero", "zero", "clean", "flush"]))
        load(a)
    elif k < 0.9:
        store(a)
        E(R.choice(["fence", "fence w, r", "fence rw, w"]))
        load(a)
    elif k < 0.95:
        E("li x29, 0x10000000")
        E("sb %s, 7(x29)" % last[0])
        E("lbu %s, 7(x29)" % x())
    else:                                     # not aligned: an exception behind a store
        store(a)
        E("%s %s, %d(%s)" % (R.choice(["ld", "sd", "lw", "sw"]), x(), a + R.randrange(1, 8), b))


def loop(depth):
    t = L()
    E("li x30, %d" % R.choice([3, 5, 9, 20]))
    out.append(t + ":")
    for _ in range(R.randrange(1, 7)):
        step(1)
    if R.random() < 0.7:
        rnd()
    E("addi x30, x30, -1")
    E("bnez x30, " + t)


def step(depth):
    k = R.random()
    if k < MIX:
        other(3)
    elif k < 0.40:
        store(R.choice(SPOT))
    elif k < 0.58:
        load(R.choice(SPOT))
    elif k < 0.64:
        work()
    elif k < 0.76:
        exact()
    elif k < 0.83:
        parts()
    elif k < 0.93:
        branch(depth)
    elif k < 0.96:
        frame()
    else:
        special()


first = [True]


def op(depth):
    if first[0]:
        first[0] = False
        E("li x27, %d" % (R.getrandbits(63) | 1))
        if SYN:                               # without translation, the windows are the same
            E("li x4, %d" % gen.tag(gen.W2 + 4096 * (PERM if gen.W1 != gen.W2 else 0) + 2048))
        for r in ("x22", "x23", "x24", "x25", "x26"):
            E("li %s, %d" % (r, R.choice([1, 3, 7, R.getrandbits(31)])))
    if depth == 0 and R.random() < 0.10:
        loop(depth)
    elif depth == 0 and R.random() < 0.05:
        E("call fn%d" % R.randrange(gen.NFN))
    else:
        step(depth)


gen.op = op
gen.body = R.randrange(200, 450)
s = R.getstate()
PERM = R.randrange(16)                        # main() asks for this number first: page n of window 1 is page n ^ PERM of window 2
R.setstate(s)
gen.main()
