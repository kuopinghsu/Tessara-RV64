#!/usr/bin/env python3
"""Random programs made mostly of floating-point instructions.  usage: gen_fp.py SEED > test.S

The surroundings are those of gen.py: S or U mode behind Sv39, page faults, timer interrupts, protection.  The program itself keeps both
floating-point pipes busy, which the mixture of gen.py hardly ever does:
  chains next to each other, so that two results, and two sets of exception flags, come in the same cycle; then the flags are read
  operations of both pipes with those that only the first one has: conversions, comparisons, moves, divisions and square roots
  results that one operation takes from the other pipe, as soon as they are there or some cycles later
  operands from loads that hit, that miss, and that wait for a store: what has started with them has to start again
  branches that depend on a comparison or on a random number, with long and short operations on the wrong path
  rounding modes that change between operations, with fixed and with dynamic rounding
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen
from gen import E, L, R, out, x

gen.HEAVY = False
gen.XR.remove("x27")                          # random numbers for the branches
other = gen.op                                # the mixture of gen.py
MIX = R.choice([0.03, 0.1, 0.25])             # part of other instructions
SGL = R.choice([0.1, 0.3, 0.5])               # part of single precision
SPOT = [R.randrange(-32, 32) * 8 for _ in range(6)]
GOOD = ["f%d" % i for i in range(24, 32)]     # ordinary numbers in double precision, hardly ever written
RM = ["", "", "", "", ", rtz", ", rdn", ", rup", ", rmm"]
last = ["f1", "f2"]                           # the newest results


def f():
    return "f%d" % R.randrange(24)


def src():
    k = R.random()
    return R.choice(last) if k < 0.35 else R.choice(GOOD) if k < 0.6 else f()


def done(d):
    last[R.randrange(2)] = d


def p():
    return "s" if R.random() < SGL else "d"


def rnd():
    for o, n in (("slli", 13), ("srli", 7), ("slli", 17)):
        E("%s x29, x27, %d" % (o, n))
        E("xor x27, x27, x29")


def fma(d=None, a=None):
    """both pipes: add, multiply, multiply-add"""
    d, a, t = d or f(), a or src(), p()
    k = R.random()
    if k < 0.45:
        E("f%s.%s %s, %s, %s, %s%s" % (R.choice(["madd", "msub", "nmadd", "nmsub"]), t, d, a, src(), src(), R.choice(RM)))
    else:
        E("f%s.%s %s, %s, %s%s" % (R.choice(["add", "sub", "mul"]), t, d, a, src(), R.choice(RM)))
    done(d)


def simple():
    """both pipes: FP source and FP destination, one or two cycles"""
    d, t = f(), p()
    k = R.random()
    if k < 0.45:
        E("fsgnj%s.%s %s, %s, %s" % (R.choice(["", "n", "x"]), t, d, src(), src()))
    elif k < 0.8:
        E("f%s.%s %s, %s, %s" % (R.choice(["min", "max", "minm", "maxm"]), t, d, src(), src()))
    else:
        E("fround%s.%s %s, %s%s" % (R.choice(["", "nx"]), t, d, src(), R.choice(RM)))
    done(d)


def first():
    """only the first pipe"""
    k, t = R.random(), p()
    if k < 0.2:
        d = f()
        E("fcvt.%s %s, %s" % (R.choice(["s.d", "d.s", "h.s", "s.h", "h.d", "d.h"]), d, src()))
        done(d)
    elif k < 0.4:
        d = f()
        E("fcvt.%s.%s %s, %s" % (t, R.choice(["w", "wu", "l", "lu"]), d, x()))
        done(d)
    elif k < 0.55:
        E("fcvt.%s.%s %s, %s%s" % (R.choice(["w", "wu", "l", "lu"]), t, gen.xz(), src(), R.choice(RM)))
    elif k < 0.75:
        E("f%s.%s %s, %s, %s" % (R.choice(["eq", "lt", "le", "leq", "ltq"]), t, gen.xz(), src(), src()))
    elif k < 0.82:
        E("fclass.%s %s, %s" % (t, gen.xz(), src()))
    elif k < 0.92:
        E("fmv.x.%s %s, %s" % (R.choice("dw"), gen.xz(), src()))
    else:
        d = f()
        E("fmv.%s.x %s, %s" % (R.choice("dw"), d, x()))
        done(d)


def divide():
    d, t = f(), p()
    if R.random() < 0.6:
        E("fdiv.%s %s, %s, %s%s" % (t, d, src(), src(), R.choice(RM)))
    else:
        E("fsqrt.%s %s, %s%s" % (t, d, src(), R.choice(RM)))
    if R.random() < 0.5:
        done(d)


def any_fp():
    k = R.random()
    (fma if k < 0.6 else simple if k < 0.78 else first if k < 0.95 else divide)()


def load():
    d, t = f(), R.choice("dddwh")
    b, a = R.choice(["x2", "x3", "x4"]), R.choice(SPOT)
    k = R.random()
    if k < 0.15:                              # the line is written back first, so that the load misses
        E("addi x29, %s, %d" % (b, a))
        E("cbo.flush (x29)")
    elif k < 0.45:                            # the data come from a store
        E("fs%s %s, %d(%s)" % (t, src(), a, b))
    elif k < 0.6:                             # known late
        E("fmv.x.d x29, %s" % src())
        E("and x29, x29, x0")
        E("add x29, x29, %s" % b)
        b = "x29"
    E("fl%s %s, %d(%s)" % (t, d, a, b))
    done(d)
    if R.random() < 0.7:
        for _ in range(R.randrange(1, 4)):
            fma(a=d)


def store():
    E("fs%s %s, %d(%s)" % (R.choice("dddwh"), src(), R.choice(SPOT), R.choice(["x2", "x3", "x4"])))


def chains():
    """2 to 4 chains next to each other"""
    n = R.choice([2, 2, 3, 4])
    c = ["f%d" % i for i in R.sample(range(24), n)]
    t, keep = p(), R.random() < 0.7
    for d in c:                               # start from ordinary numbers
        E("fsgnj.d %s, %s, %s" % (d, R.choice(GOOD), R.choice(GOOD)))
    for _ in range(R.randrange(2, 9)):
        for i, d in enumerate(c):
            a = c[R.randrange(n)] if R.random() < 0.15 else d         # sometimes the result of another one
            k = R.random()
            if k < 0.5:
                E("fmadd.%s %s, %s, %s, %s" % (t, d, a, R.choice(GOOD), R.choice(GOOD)))
            elif k < 0.9 or keep:
                E("f%s.%s %s, %s, %s" % (R.choice(["add", "sub", "mul"]), t, d, a, R.choice(GOOD)))
            else:
                any_fp()
    last[:] = c[:2]


def flags():
    """exception flags of a few operations on their own; a branch reads the same flags"""
    E(R.choice(["fsflags x0", "fsflagsi 0", "csrrw %s, fflags, x0" % gen.xz()]))
    for _ in range(R.randrange(1, 7)):
        any_fp()
    E("frflags %s" % x())
    if R.random() < 0.3:
        E("fsflagsi %d" % R.randrange(32))
        fma()
        fma()
        E("csrr %s, fcsr" % x())


def rounding():
    if R.random() < 0.5:
        E("fsrmi %d" % R.randrange(5))
    else:
        E("andi x29, x27, 3")
        E("fsrm %s, x29" % gen.xz())
    for _ in range(R.randrange(1, 6)):
        any_fp()


def branch():
    """something long or short starts on the wrong path and has to disappear, with its flags"""
    t, e = L(), L()
    if R.random() < 0.4:
        E("f%s.d x29, %s, %s" % (R.choice(["lt", "le", "eq"]), src(), src()))
    else:
        E("bexti x29, x27, %d" % R.randrange(20))
        if R.random() < 0.4:
            E("mul x29, x29, x27")
    for _ in range(R.randrange(0, 3)):
        any_fp()
    E("%s x29, %s" % (R.choice(["beqz", "bnez"]), t))
    for _ in range(R.randrange(1, 7)):
        R.choice([fma, fma, simple, first, divide, load])()
    if R.random() < 0.5:
        E("j " + e)
        out.append(t + ":")
        for _ in range(R.randrange(1, 5)):
            any_fp()
        out.append(e + ":")
    else:
        out.append(t + ":")
    if R.random() < 0.4:
        E("frflags %s" % x())
    if R.random() < 0.5:
        rnd()


def fresh():
    """ordinary numbers again: what goes round for long ends as NaN or infinity"""
    d = R.choice(GOOD)
    E("addi x29, x27, %d" % R.randrange(-2048, 2048))
    E("srli x29, x29, %d" % R.choice([12, 30, 50, 60]))
    E("fcvt.d.l %s, x29" % d)
    E("fdiv.d %s, %s, %s" % (d, d, R.choice(GOOD)) if R.random() < 0.2 else "fneg.d %s, %s" % (d, d))
    E("fsgnj.d %s, %s, %s" % (f(), d, d))
    if R.random() < 0.5:                      # a number that single precision can take as it is
        E("fcvt.s.l %s, x29" % f())


def loop():
    t = L()
    E("li x30, %d" % R.choice([3, 5, 9, 20]))
    out.append(t + ":")
    for _ in range(R.randrange(1, 5)):
        step()
    if R.random() < 0.7:
        rnd()
    E("addi x30, x30, -1")
    E("bnez x30, " + t)


def step():
    k = R.random()
    if k < MIX:
        other(3)
        return
    R.choices([any_fp, chains, load, store, flags, rounding, branch, fresh], [30, 14, 14, 6, 8, 3, 12, 6])[0]()


begun = [False]


def op(depth):
    if not begun[0]:
        begun[0] = True
        E("li x27, %d" % (R.getrandbits(63) | 1))
        for r in GOOD:
            E("li x29, %d" % R.choice([0x3ff0000000000000 | R.getrandbits(52), 0xbfe0000000000000 | R.getrandbits(50), R.randrange(0x3c0, 0x440) << 52 | R.getrandbits(52)]))
            E("fmv.d.x %s, x29" % r)
    if depth == 0 and R.random() < 0.08:
        loop()
    elif depth == 0 and R.random() < 0.04:
        E("call fn%d" % R.randrange(gen.NFN))
    else:
        step()


gen.op = op
gen.body = R.randrange(200, 400)
gen.main()
