#!/usr/bin/env python3
"""Constrained-random program generator for the lockstep simulator.

usage: gen.py SEED > test.S

A program runs in S or U mode behind Sv39 with timer interrupts.  The machine
mode handler demand-maps pages, and every interrupt takes a random page away
again, so loads, stores and fetches fault at arbitrary places.  In every second
program the interrupts also close pages of data, code or page tables with the
physical memory protection; the access fault opens them again.  In half of the
programs an event counter overflows again and again, which interrupts as well.
Half of the programs have pointers with tags (pointer masking).  Some of these
run without translation or in M mode, there also with MPRV.  Interrupts and the
program itself change the masking; the fault that follows switches it on again.
"""
import random
import sys

seed = int(sys.argv[1])
R = random.Random(seed)
XR = ["x%d" % i for i in range(5, 29)]        # x2/x3/x4: bases, x29: temp, x30/x31: loops
NPG = 16                                      # physical data pages
W1 = 0x1000000000                             # two virtual windows onto them
W2 = 0xFFFFFFC000000000
out = []
lab = [0]
S = R.random() < 0.6                          # supervisor or user mode
ALIAS = R.random() < 0.6                      # run from 4 KiB code pages
HEAVY = R.random() < 0.33                     # mostly memory operations in a small area
NFN = 12
body = R.randrange(900, 1600)
loops = R.randrange(6, 14)
tick = R.choice([300, 1000, 4000, 20000])
U = 0 if S else 0x10
PMP = R.random() < 0.5                        # interrupts change the memory protection, too
HPM = R.random() < 0.5                        # interrupts of an event counter: event, privilege modes in which it stands still
EVT = R.choice([1, 2, 2, 8, 9, R.randrange(1, 32), R.randrange(1, 32), R.randrange(32, 111)]) | R.choice([0, 0, 1, 2, 4, 4, 5, 6]) << 60    # 4: M, 2: S, 1: U mode
OVF = R.choice([500, 2000, 9000])
ENV = R.choice([0xf0, 0xf0, 0xf0, 0x40, 0x80, 0])   # cache-block operations allowed below M mode: menvcfg, senvcfg
CTR = R.choice([0x7ff, 0x7ff, 0x3ff, 0x557])      # counters that can be read there
hot = [R.randrange(0, 4096 - 64) & ~7 for _ in range(4)]

# Pointer masking.  It has a random generator of its own, so the other programs do not depend on it
T = random.Random(seed ^ 0x504D4D)
PM = T.random() < 0.5
KIND = T.choice(["sv39", "sv39", "bare", "m", "mprv"]) if PM else "sv39"   # mprv: M mode, but data accesses with the rights of U or S mode
PMM = [T.choice([0, 2, 2, 3, 3, 3]) if PM else 0 for _ in range(3)]        # field PMM for U, S and M mode: 2 for 7 bits, 3 for 16
EFF = {"sv39": [int(S)], "bare": [int(S)], "m": [3, 1, 0], "mprv": [1, 0]}[KIND]     # modes whose setting the accesses use
if KIND in ("bare", "m"):
    W1 = W2 = 0x80200000                      # physical address of the data, see link.ld
if KIND in ("m", "mprv"):
    S, U = True, 0x10
    PMM[0] = PMM[1] = PMM[2] = T.choice([2, 3, 3])
if KIND != "sv39":
    ALIAS = False
TAGS = {0: 0, 2: 0xFE00, 3: 0xFFFF}[PMM[min(EFF[0], 2)]]                   # address bits 63:48 that may be anything


def tag(a):
    """the address a with other upper bits; now and then in bits that count, too"""
    if not PM or T.random() < 0.2:
        return a
    return a ^ ((T.choice([T.getrandbits(16), 0xFFFF, 0x8000, 0x0200]) & (TAGS if T.random() < 0.98 else 0xFFFF)) << 48)


def E(s):
    out.append("    " + s)


def L():
    lab[0] += 1
    return "L%d" % lab[0]


def x():
    return R.choice(XR)


def xz():
    """Destination of an integer result of the FPU, sometimes x0: the FPU writes that nowhere."""
    return "x0" if R.random() < 0.15 else x()


def f():
    return "f%d" % R.randrange(32)


def ea(sz):
    """address operand for an access of sz bytes"""
    k = R.random()
    base = R.choice(["x3", "x4", "x2"])
    if k < 0.45:
        o = R.randrange(0, 64)
        if R.random() < 0.985:
            o &= -sz
        return "%d(%s)" % (o, base)
    if k < 0.65:
        return "%d(%s)" % (R.randrange(-2048, 2040) & -sz, base)
    if k < 0.85:
        E("andi x29, %s, %d" % (x(), R.choice([0x7f8, 0x38])))
        E("add x29, x29, %s" % base)
        return "%d(x29)" % (R.randrange(0, 256) & -sz)
    E("li x29, %d" % tag(R.choice([W1, W2]) + R.randrange(NPG) * 4096 + R.choice(hot)))
    return "%d(x29)" % (R.randrange(0, 64) & -sz)


ALU = ("add sub sll slt sltu xor srl sra or and addw subw sllw srlw sraw sh1add sh2add sh3add add.uw sh1add.uw "
       "sh2add.uw sh3add.uw andn orn xnor max maxu min minu rol ror rolw rorw bclr bext binv bset czero.eqz czero.nez").split()
ALUI = "addi slti sltiu xori ori andi addiw".split()
SHI = "slli srli srai rori bclri bexti binvi bseti slli.uw".split()
SHIW = "slliw srliw sraiw roriw".split()
UN = "clz ctz cpop clzw ctzw cpopw sext.b sext.h zext.h orc.b rev8".split()
MUL = "mul mulh mulhsu mulhu mulw".split()
DIV = "div divu rem remu divw divuw remw remuw".split()
LDS = [("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4), ("lwu", 4), ("ld", 8), ("ld", 8), ("ld", 8)]
STS = [("sb", 1), ("sh", 2), ("sw", 4), ("sd", 8), ("sd", 8)]
RM = ["rne", "rtz", "rdn", "rup", "rmm", "dyn", "dyn"]
RMN = {"rne": 0, "rtz": 1, "rdn": 2, "rup": 3, "rmm": 4, "dyn": 7}
AMO = "amoadd amoswap amoxor amoor amoand amomin amomax amominu amomaxu".split()


def small():
    """Zcb, may-be-operations, wrs, cache blocks and the parts of an sfence.vma; the last ones are illegal in U mode"""
    c = ["x%d" % i for i in R.sample(range(8, 16), 3)]
    k = R.random()
    if R.random() < 0.15:
        block()
    if k < 0.35:
        i, o = R.choice([("c.lbu", 1), ("c.lhu", 2), ("c.lh", 2), ("c.sb", 1), ("c.sh", 2)])
        E("addi %s, %s, %d" % (c[0], R.choice(["x3", "x4"]), R.randrange(0, 64) & ~3))
        E("%s %s, %d(%s)" % (i, R.choice(c), R.randrange(0, 4) & -o, c[0]))
    elif k < 0.55:
        E("%s %s" % (R.choice(["c.zext.b", "c.sext.b", "c.zext.h", "c.sext.h", "c.zext.w", "c.not"]), c[0]))
    elif k < 0.65:
        E("c.mul %s, %s" % (c[0], R.choice(c)))
    elif k < 0.75:
        E("mop.r.%d %s, %s" % (R.randrange(32), xz(), x()))
    elif k < 0.85:
        E("mop.rr.%d %s, %s, %s" % (R.randrange(8), xz(), x(), x()))
    elif k < 0.92:
        E("c.mop.%d" % R.randrange(1, 16, 2))
    elif k < 0.96:
        E(R.choice(["wrs.nto", "wrs.sto"]))
    else:
        E("sfence.w.inval")
        E("sinval.vma %s, x0" % R.choice(["x0", "x3", "x4"]))
        E("sfence.inval.ir")


def block():
    """a line becomes zero or is written back, with accesses to it around that"""
    b, a = R.choice(["x2", "x3", "x4"]), R.randrange(-256, 256)
    if R.random() < 0.2:
        E("li x29, %d" % tag(R.choice([W1, W2]) + R.randrange(NPG) * 4096 + R.choice(hot)))
    else:
        E("addi x29, %s, %d" % (b, a))
    for _ in range(R.randrange(0, 3)):
        ld, st, o = near((a & -64) + (R.randrange(0, 64) & ~7))
        E("%s, %d(%s)" % (R.choice([ld, st, st]), o, b))
    E("cbo.%s (x29)" % R.choice(["zero", "zero", "zero", "clean", "flush"]))
    for _ in range(R.randrange(0, 4)):
        ld, st, o = near((a & -64) + (R.randrange(0, 64) & ~7))
        E("%s, %d(%s)" % (R.choice([ld, ld, st]), o, b))


def masking():
    """another setting for a few instructions, or for as long as nobody needs the right one"""
    k = T.random()
    if not S:                             # U mode cannot change it, only the interrupts do
        return
    if k < 0.4:                           # with MXR nothing is masked below M mode
        c, v, w = "sstatus", 1 << 19, 0
    elif k < 0.6 and KIND == "m":         # the rights of another mode, U or S, with or without translation
        c, v, w = "mstatus", 1 << 17, T.choice([0, 0x800])
    elif k < 0.8 and KIND == "mprv":      # S instead of U mode until the next trap
        c, v, w = "mstatus", 0, 0x800
    elif KIND in ("m", "mprv"):
        c, v, w = T.choice(["mseccfg", "menvcfg", "senvcfg"]), 0, -(T.choice([1, 3]) << 32)
    elif KIND == "bare":                  # translation on: the data have the same address there
        E("la x29, root")
        E("srli x29, x29, 12")
        E("bseti x29, x29, 63")
        E("csrw satp, x29")
        for _ in range(T.randrange(1, 5)):
            op(3)
        E("csrw satp, x0")
        return
    else:
        c, v, w = "senvcfg", 0, -(1 << 32)
    E("li x29, %d" % abs(v | w))
    E("%s %s, x29" % ("csrc" if w < 0 else "csrs", c))
    for _ in range(T.randrange(0, 5)):
        op(3)
    if v:
        E("li x29, %d" % v)
        E("csrc %s, x29" % c)


def op(depth):
    if PM and T.random() < 0.012:
        masking()
    if R.random() < 0.05:
        return small()
    if HEAVY and R.random() < 0.35:
        return R.choice([late_store, late_store, burst, close])()
    k = R.random()
    if k < 0.24:
        E("%s %s, %s, %s" % (R.choice(ALU), x(), x(), x()))
    elif k < 0.33:
        E("%s %s, %s, %d" % (R.choice(ALUI), x(), x(), R.randrange(-2048, 2048)))
    elif k < 0.37:
        E("%s %s, %s, %d" % (R.choice(SHI), x(), x(), R.randrange(64)))
    elif k < 0.39:
        E("%s %s, %s, %d" % (R.choice(SHIW), x(), x(), R.randrange(32)))
    elif k < 0.42:
        E("%s %s, %s" % (R.choice(UN), x(), x()))
    elif k < 0.44:
        E("li %s, %d" % (x(), R.choice([R.getrandbits(64), R.getrandbits(32), R.getrandbits(12), 1 << 63, -1])))
    elif k < 0.47:
        E("%s %s, %s, %s" % (R.choice(MUL), x(), x(), x()))
    elif k < 0.485:
        E("%s %s, %s, %s" % (R.choice(DIV), x(), x(), x()))
    elif k < 0.60:
        i, s = R.choice(LDS)
        a = ea(s)
        E("%s %s, %s" % (i, x(), a))
    elif k < 0.70:
        i, s = R.choice(STS)
        a = ea(s)
        E("%s %s, %s" % (i, x(), a))
    elif k < 0.712:
        late_store()
    elif k < 0.722:
        burst()
    elif k < 0.735:                       # store followed by a dependent load
        a = R.randrange(0, 64) & ~7
        r = x()
        E("sd %s, %d(x3)" % (x(), a))
        E("ld %s, %d(x3)" % (r, a))
        E("add %s, %s, %s" % (x(), r, x()))
    elif k < 0.755:
        d = R.choice([".w", ".d"])
        E("li x29, %d" % tag(R.choice([W1, W2]) + R.randrange(NPG) * 4096 + R.choice(hot)))
        if R.random() < 0.6:
            E("%s%s%s %s, %s, (x29)" % (R.choice(AMO), d, R.choice(["", ".aq", ".rl", ".aqrl"]), x(), x()))
        else:
            E("lr%s %s, (x29)" % (d, x()))
            if R.random() < 0.7:
                E("addi %s, %s, 1" % (x(), x()))
            if R.random() < 0.9:
                E("sc%s %s, %s, (x29)" % (d, x(), x()))
    elif k < 0.90:
        fp()
    elif k < 0.965:
        branchy(depth)
    else:
        rare()


def near(a):
    """a load, a store (both with their register) and the offset of an access that overlaps the 8 bytes at a (or almost)"""
    z = R.choice([1, 2, 4, 8, 8])
    ld = R.choice({1: ["lb", "lbu"], 2: ["lh", "lhu"], 4: ["lw", "lwu"], 8: ["ld"]}[z]) + " " + x()
    st = {1: "sb", 2: "sh", 4: "sw", 8: "sd"}[z] + " " + x()
    if z > 1:                             # one of the two or both may be floating point
        t = {2: "h", 4: "w", 8: "d"}[z]
        if R.random() < 0.2:
            ld = "fl%s %s" % (t, f())
        if R.random() < 0.2:
            st = "fs%s %s" % (t, f())
    return ld, st, a + (R.randrange(0, 8) & -z) + (8 if R.random() < 0.15 else 0)


def late_store():
    """stores to one place; the address of the last one is known late, loads run ahead of it"""
    b, a = R.choice(["x3", "x4"]), R.randrange(0, 64) & ~7
    slow = R.choice(["div x29, %s, %s", "mul x29, %s, %s", "remw x29, %s, %s"]) % (x(), x())
    first = R.random() < 0.7
    if first:
        E(slow)
    for _ in range(R.randrange(0, 3)):
        _, st, o = near(a)
        E("%s, %d(%s)" % (st, o, b))
    if not first:
        E(slow)
    E("and x29, x29, x0")
    for _ in range(R.randrange(0, 12)):
        E("addi x29, x29, 0")
    E("add x29, x29, " + b)
    _, st, o = near(a)
    E("%s, %d(x29)" % (st, o))
    for _ in range(R.randrange(1, 6)):
        ld, st, o = near(a)
        E("%s, %d(%s)" % (ld if R.random() < 0.8 else st, o, b))


def close():
    """overlapping loads and stores of all sizes, integer and FP, through two pointers"""
    a = R.randrange(0, 128) & ~7
    for _ in range(R.randrange(3, 9)):
        ld, st, o = near(a)
        b = R.choice(["x3", "x3", "x4"])
        k = R.random()
        if k < 0.5:
            E("%s, %d(%s)" % (ld, o, b))
        elif k < 0.85:
            E("%s, %d(%s)" % (st, o, b))
        elif k < 0.93:
            E("fld %s, %d(%s)" % (f(), a, b))
        else:
            E("fsd %s, %d(%s)" % (f(), a, b))


def burst():
    """many loads in a row, some depend on each other, a few stores between them"""
    b = R.choice(["x2", "x3", "x4"])
    for _ in range(R.randrange(4, 14)):
        k, o = R.random(), R.randrange(-256, 256)
        ld, st, d = near(o & ~7)
        if k < 0.6:
            E("%s, %d(%s)" % (ld, d, b))
        elif k < 0.7:
            E("fld %s, %d(%s)" % (f(), o & ~7, b))
        elif k < 0.85:                    # address from a load
            E("lbu x29, %d(%s)" % (o, b))
            E("add x29, x29, " + b)
            E("%s %s, %d(x29)" % (("ld", x(), 0) if R.random() < 0.02 else ("lbu", x(), o)))
        else:
            E("%s, %d(%s)" % (st, d, b))


FLI = ("-0x1p+0 min 0x1p-16 0x1p-15 0x1p-8 0x1p-7 0x1p-4 0x1p-3 0x1p-2 0x1.4p-2 0x1.8p-2 0x1.cp-2 0x1p-1 0x1.4p-1 0x1.8p-1 0x1.cp-1 0x1p+0 "
       "0x1.4p+0 0x1.8p+0 0x1.cp+0 0x1p+1 0x1.4p+1 0x1.8p+1 0x1p+2 0x1p+3 0x1p+4 0x1p+7 0x1p+8 0x1p+15 0x1p+16 inf nan").split()


def zfa(s, rm):
    k = R.random()
    if k < 0.25:
        E("%s%s %s, %s, %s" % (R.choice(["fminm", "fmaxm"]), s, f(), f(), f()))
    elif k < 0.45:
        E("%s%s %s, %s, %s" % (R.choice(["fltq", "fleq"]), s, xz(), f(), f()))
    elif k < 0.75:                        # a number near 2^52 or 2^23, too: there the last bits are lost
        a = f()
        if R.random() < 0.6:
            E("srai x29, %s, %d" % (x(), R.randrange(8, 64)))
            E("fcvt%s.l %s, x29" % (s, a) if R.random() < 0.5 else "fcvt%s.l %s, x29\n    fdiv%s %s, %s, %s" % (s, a, s, a, a, f()))
        E("%s%s %s, %s, %s" % (R.choice(["fround", "froundnx"]), s, f(), a, rm))
    elif k < 0.85:
        E("fcvtmod.w.d %s, %s, rtz" % (xz(), f()))
    else:
        E("fli%s %s, %s" % (s, f(), R.choice(FLI)))


def widen(s, d, a, rm):
    """fcvt.s.h or fcvt.d.h; the assembler takes no rounding mode for them"""
    E(".insn r 0x53, %d, 0x2%d, %s, %s, f2" % (RMN[rm], s == ".d", d, a))


def half(s, rm):
    """half precision (Zfhmin)"""
    k = R.random()
    if k < 0.18:
        E("fcvt.h%s %s, %s, %s" % (s, f(), f(), rm))
    elif k < 0.32:
        widen(s, f(), f(), rm)
    elif k < 0.44:                        # a number that is in the range of the format, or close to its limits
        a = f()
        E("srai x29, %s, %d" % (x(), R.randrange(36, 64)))
        E("fcvt%s.l %s, x29" % (s, a))
        if R.random() < 0.6:
            E("li x29, %d" % (0xffffffff00000000 | R.randrange(103 - 14, 128) << 23 if s == ".s" else R.randrange(999 - 14, 1024) << 52))
            E("fmv%s.x f31, x29" % (".w" if s == ".s" else ".d"))
            E("fmul%s %s, %s, f31" % (s, a, a))
        E("fcvt.h%s %s, %s, %s" % (s, f(), a, rm))
    elif k < 0.56:                        # there and back, through memory in between
        a, b = f(), ea(2)
        E("fcvt.h%s %s, %s, %s" % (s, a, f(), rm))
        E("fsh %s, %s" % (a, b))
        E("%s %s, %s" % (R.choice([("flh", a), ("flh", a), ("lhu", x()), ("lh", x())]) + (b,)))
        widen(R.choice([".s", ".d"]), f(), a, rm)
    elif k < 0.66:
        E("fmv.x.h %s, %s" % (xz(), f()))
    elif k < 0.76:
        E("fmv.h.x %s, %s" % (f(), x()))
    elif k < 0.97:
        a = ea(2)
        E("%s %s, %s" % (R.choice(["flh", "fsh"]), f(), a))
    else:                                 # nearly always illegal: needs Zfh, or a format or a rounding mode that does not exist
        op = R.choice([0, 1, 2, 3, 4, 5, 8, 11, 20, 24, 26, 28, 30]) << 27 | R.choice([2, 2, 2, 3]) << 25
        E(".word 0x%08x" % (op | R.choice([R.randrange(32), R.randrange(6)]) << 20 | R.randrange(32) << 15 | R.randrange(8) << 12 | int(x()[1:]) << 7 | 0x53))


def fp():
    k = R.random()
    s = R.choice([".s", ".d", ".d"])
    rm = R.choice(RM)
    if R.random() < 0.08:
        return zfa(s, rm)
    if R.random() < 0.15:
        return half(s, rm)
    if k < 0.18:
        i, z = ("flw", 4) if s == ".s" else ("fld", 8)
        a = ea(z)
        E("%s %s, %s" % (i, f(), a))
    elif k < 0.32:
        i, z = ("fsw", 4) if s == ".s" else ("fsd", 8)
        a = ea(z)
        E("%s %s, %s" % (i, f(), a))
    elif k < 0.52:
        E("%s%s %s, %s, %s, %s" % (R.choice(["fadd", "fsub", "fmul"]), s, f(), f(), f(), rm))
    elif k < 0.64:
        E("%s%s %s, %s, %s, %s, %s" % (R.choice(["fmadd", "fmsub", "fnmsub", "fnmadd"]), s, f(), f(), f(), f(), rm))
    elif k < 0.67:
        E("fdiv%s %s, %s, %s, %s" % (s, f(), f(), f(), rm))
    elif k < 0.69:
        E("fsqrt%s %s, %s, %s" % (s, f(), f(), rm))
    elif k < 0.75:
        E("%s%s %s, %s, %s" % (R.choice(["fsgnj", "fsgnjn", "fsgnjx", "fmin", "fmax"]), s, f(), f(), f()))
    elif k < 0.80:
        E("%s%s %s, %s, %s" % (R.choice(["feq", "flt", "fle"]), s, xz(), f(), f()))
    elif k < 0.86:
        E("fcvt.%s%s %s, %s, %s" % (R.choice(["w", "wu", "l", "lu"]), s, xz(), f(), rm))
    elif k < 0.92:
        i = R.choice(["w", "wu", "l", "lu"])
        exact = s == ".d" and i[0] == "w"
        E("fcvt%s.%s %s, %s%s" % (s, i, f(), x(), "" if exact else ", " + rm))
    elif k < 0.94:
        if s == ".s":
            E("fcvt.s.d %s, %s, %s" % (f(), f(), rm))
        else:
            E("fcvt.d.s %s, %s" % (f(), f()))
    elif k < 0.96:
        E("fclass%s %s, %s" % (s, xz(), f()))
    elif k < 0.98:
        E("fmv.x.%s %s, %s" % ("w" if s == ".s" else "d", xz(), f()))
    else:
        E("fmv.%s.x %s, %s" % ("w" if s == ".s" else "d", f(), x()))


def branchy(depth):
    k = R.random()
    if k < 0.45 or depth > 2:
        t = L()
        E("%s %s, %s, %s" % (R.choice(["beq", "bne", "blt", "bge", "bltu", "bgeu"]), x(), R.choice([x(), "x0"]), t))
        for _ in range(R.randrange(1, 6)):
            op(3)
        out.append(t + ":")
    elif k < 0.60 and depth == 0:
        t = L()
        E("li x30, %d" % R.randrange(2, 9))
        out.append(t + ":")
        for _ in range(R.randrange(3, 10)):
            op(3)
        E("addi x30, x30, -1")
        E("bnez x30, " + t)
    elif k < 0.80:
        E("call fn%d" % R.randrange(NFN))
    elif k < 0.90:                        # indirect jump depending on data
        t, e, n = L(), L(), R.choice([2, 4])
        E("andi x29, %s, %d" % (x(), (n - 1) * 8))
        E("la x1, " + t)
        E("add x29, x29, x1")
        E("jr x29")
        out.append("    .p2align 3\n    .option push\n    .option norvc\n%s:" % t)
        for i in range(n):
            E("addi %s, %s, %d" % (x(), x(), i))
            E("j " + e)
        out.append("    .option pop\n%s:" % e)
    else:
        E("j 1f")
        E(".word %d" % R.getrandbits(32))
        out.append("1:")


def rare():
    k = R.random()
    if k < 0.10:
        E(R.choice(["fence", "fence rw, w", "fence.tso"]))
    elif k < 0.16:
        E("fence.i")
    elif k < 0.24:
        E("csrr %s, %s" % (x(), R.choice(["cycle", "time", "instret", "hpmcounter3", "hpmcounter4", "hpmcounter6", "hpmcounter9", "hpmcounter10", "0xda0"])))
    elif k < 0.36:
        E(R.choice(["csrr %s, fcsr" % x(), "fsrmi %s, %d" % (x(), R.randrange(5)), "fsflags %s, %s" % (x(), x()),
                    "frflags " + x(), "csrrs %s, fflags, %s" % (x(), x()),
                    "csrrwi %s, frm, %d" % (x(), R.randrange(5) if R.random() < .95 else 5)]))
    elif k < 0.44:
        # an illegal word of 32 bits; 0xffffffff would be longer, and Spike then reads into the next page
        E(R.choice(["ecall", "ebreak", ".word 0xfffffffb", ".half 0", "csrr x5, mstatus", "csrw cycle, x5"]))
    elif k < 0.52 and S:
        E(R.choice(["sfence.vma", "sfence.vma x29, x0", "csrrw %s, sscratch, %s" % (x(), x()),
                    "csrrw %s, stval, %s" % (x(), x()), "csrr %s, sstatus" % x(), "csrrs %s, sepc, %s" % (x(), x()),
                    "csrrci %s, sscratch, 21" % x()]))
    elif k < 0.60:                        # uncached device registers
        E("li x29, 0x%x" % tag(0x10000000))
        E("sb %s, 7(x29)" % x())
        E("lbu %s, 7(x29)" % x())
    elif k < 0.66:
        E("li x29, 0x%x" % tag(0x200b800))
        E(R.choice(["ld %s, 2040(x29)", "lw %s, 2044(x29)"]) % x())
    elif k < 0.80:                        # self-modifying code
        t = L()
        E("li x29, %d" % R.choice([0x00000013, 0x00128293 | (R.randrange(1, 200) << 20), 0x00730333, 0x40c585b3]))
        E("la x1, " + t)
        E("sw x29, 0(x1)")
        E("fence.i")
        out.append("    .p2align 2\n    .option push\n    .option norvc\n%s:\n    nop\n    .option pop" % t)
    elif k < 0.86:
        E("li %s, %d" % (R.choice(["x3", "x4"]), tag(R.choice([W1, W2]) + R.randrange(NPG - 1) * 4096 + 2048)))
    elif k < 0.90 and S:
        E("wfi")
    else:
        E("lui %s, %d" % (x(), R.randrange(1 << 20)))
        E("auipc %s, %d" % (x(), R.randrange(1 << 20)))


def pointer(entry, table):
    """install a pointer to a page table: entry = 'base register offset' text"""
    return """    la   t1, %s
    srli t1, t1, 2
    ori  t1, t1, 1
    sd   t1, %s
""" % (table, entry)


PRE = """# seed @SEED@: @MODE@ mode, timer every @TICK@ ticks
    .section .text.init, "ax"
    .globl _start
_start:
    la   sp, save
    csrw mscratch, sp
    la   t0, handler
    csrw mtvec, t0
    li   t0, @CTR@
    csrw mcounteren, t0
    csrw scounteren, t0
    li   t0, @ENV@
    csrw menvcfg, t0
    csrw senvcfg, t0
@PMM@
@HPM@
    li   t0, -1             # the last PMP entry opens all memory
    csrw pmpaddr15, t0
    li   t0, 0x1f << 56
    csrw pmpcfg2, t0
    # code: identity gigapage and a 4 KiB alias at 0x20_0000_0000
    la   t0, root
    li   t1, (0x80000000 >> 2) | 0xcf | @U@
    sd   t1, 2*8(t0)
@ROOT@
    la   t0, l1dev
    li   t1, (0x02000000 >> 2) | 0xc7 | @U@
    sd   t1, 16*8(t0)
    li   t1, (0x10000000 >> 2) | 0xc7 | @U@
    sd   t1, 128*8(t0)
@L1@
    # data windows: 16 pages each, the second one permuted
    la   t0, l0a
    la   t1, l0b
    la   t2, data
    li   t3, 0
1:  slli t4, t3, 12
    add  t4, t4, t2
    srli t4, t4, 2
    ori  t4, t4, 0xc6 | @U@
    slli t5, t3, 3
    add  t5, t5, t0
    sd   t4, 0(t5)
    xori t5, t3, @PERM@
    slli t5, t5, 3
    add  t5, t5, t1
    sd   t4, 0(t5)
    addi t3, t3, 1
    li   t5, 16
    blt  t3, t5, 1b
    la   t0, l0c
    li   t1, (0x80000000 >> 2) | 0xcf | @U@
    li   t3, 128
1:  sd   t1, 0(t0)
    addi t1, t1, 0x400
    addi t0, t0, 8
    addi t3, t3, -1
    bnez t3, 1b
    la   t0, root
    srli t0, t0, 12
    li   t1, 8
    slli t1, t1, 60
    or   t0, t0, t1
    csrw satp, @SATP@
    sfence.vma
    li   t0, 0x200bff8
    ld   t1, 0(t0)
    addi t1, t1, @FIRST@
    li   t0, 0x2004000
    sd   t1, 0(t0)
    li   t0, @MIE@
    csrw mie, t0
    li   t0, 0x1800
    csrc mstatus, t0
    li   t0, 0x6080 | @MPP@
    csrs mstatus, t0
    csrw fcsr, x0
    la   t0, main
@ALIAS@
    csrw mepc, t0
"""

HANDLER = """
    .p2align 2
handler:
    csrrw sp, mscratch, sp
    sd   t0, 0(sp)
    sd   t1, 8(sp)
    sd   t2, 16(sp)
    sd   t3, 24(sp)
    csrr t0, mcause
    bltz t0, @IRQ@
    li   t1, 12
    beq  t0, t1, pfault
    li   t1, 13
    beq  t0, t1, pfault
    li   t1, 15
    beq  t0, t1, pfault
@PMPFLT@
@PMFLT@
    li   t1, 8
    beq  t0, t1, sysc
    li   t1, 9
    beq  t0, t1, sysc
skip:                       # step over the instruction
    csrr t0, mepc
    slli t1, t0, 33
    srli t1, t1, 33         # physical address of the code
    li   t2, 0x80000000
    or   t1, t1, t2
    lhu  t1, 0(t1)
@PMLBU@
    andi t1, t1, 3
    addi t0, t0, 2
    li   t2, 3
    bne  t1, t2, 1f
    addi t0, t0, 2
1:  csrw mepc, t0
hret:
    ld   t0, 0(sp)
    ld   t1, 8(sp)
    ld   t2, 16(sp)
    ld   t3, 24(sp)
    csrrw sp, mscratch, sp
    mret
sysc:
    li   t1, 0x7eadbeef
    bne  x31, t1, skip
    li   t0, 1
    la   t1, tohost
    sd   t0, 0(t1)
1:  j    1b
findpte:                    # t1 = va -> t2 = &pte (clobbers t3, returns through t0)
    srli t2, t1, 12
    andi t2, t2, 0x7f
    slli t2, t2, 3
    srli t3, t1, 36
    li   t1, 1
    beq  t3, t1, 1f
    li   t1, 2
    beq  t3, t1, 2f
    la   t1, l0b
    j    3f
1:  la   t1, l0a
    j    3f
2:  la   t1, l0c
3:  add  t2, t2, t1
    jr   t0
pfault:
    csrr t1, mtval
@PMPAGE@
    jal  t0, findpte
    ld   t1, 0(t2)
    csrr t3, mcause
    ori  t1, t1, 0x41       # V, A
    li   t0, 15
    bne  t3, t0, 1f
    ori  t1, t1, 0x80       # D
1:  sd   t1, 0(t2)
    ld   t0, 32(sp)         # fence only every fourth time
    addi t0, t0, 1
    sd   t0, 32(sp)
    andi t0, t0, 3
    bnez t0, hret
    sfence.vma
    j    hret
@OVF@
irq:                        # take a page away
    li   t0, 0x200bff8
    ld   t1, 0(t0)
    ld   t2, 40(sp)         # xorshift generator
    slli t3, t2, 13
    xor  t2, t2, t3
    srli t3, t2, 7
    xor  t2, t2, t3
    slli t3, t2, 17
    xor  t2, t2, t3
    sd   t2, 40(sp)
    li   t3, @TICK@
    remu t3, t2, t3
    add  t1, t1, t3
    addi t1, t1, 60
    li   t0, 0x2004000
    sd   t1, 0(t0)
    srli t2, t2, 23
    andi t1, t2, 15
    slli t1, t1, 12
    li   t3, 0x1000000000   # data window 1
    andi t0, t2, 0x30
    beqz t0, 2f
    li   t3, 0x10
    beq  t0, t3, 1f
    li   t3, 0x2000000000   # code
    j    2f
1:  li   t3, 0xffffffc000000000
2:  add  t1, t1, t3
    jal  t0, findpte
    ld   t0, 40(sp)
    srli t0, t0, 40
    andi t0, t0, 3
    li   t3, ~0xc1          # V, A and D
    beqz t0, 3f
    li   t3, ~0x80          # D only
3:  ld   t1, 0(t2)
    and  t1, t1, t3
    sd   t1, 0(t2)
    sfence.vma
@PMIRQ@
@PMPIRQ@
    j    hret

    .text
    .p2align 4
main:
"""


PMPFLT = """    csrr t2, pmpcfg0        # access fault: open what is closed and try again
    beqz t2, 2f
    li   t1, 1
    beq  t0, t1, 1f
    li   t1, 5
    beq  t0, t1, 1f
    li   t1, 7
    bne  t0, t1, 2f
1:  csrw pmpcfg0, x0
    j    hret
2:"""
PMPIRQ = """    ld   t0, 40(sp)         # close a page: data, page tables or code; no fence
    srli t0, t0, 44
    andi t1, t0, 31
    li   t2, 24
    la   t3, data
    bltu t1, t2, 1f
    addi t1, t1, -24
    li   t3, 0x80000000
1:  slli t1, t1, 12
    add  t1, t1, t3
    srli t1, t1, 2
    srli t2, t0, 5
    andi t2, t2, 0x3ff      # one page or more
    ori  t2, t2, 0x1ff
    or   t1, t1, t2
    srli t2, t0, 15
    andi t2, t2, 7
    ori  t2, t2, 0x18
    srli t0, t0, 18
    andi t0, t0, 1
    beqz t0, 1f
    csrw pmpaddr1, t1
    slli t2, t2, 8
    li   t1, 0xff00
    csrc pmpcfg0, t1
    csrs pmpcfg0, t2
    j    hret
1:  csrw pmpaddr0, t1
    csrci pmpcfg0, 0x1f
    csrs pmpcfg0, t2"""


PMC = ["senvcfg", "menvcfg", None, "mseccfg"]
PMON = "\n".join("    li   t0, %d << 32\n    csrs %s, t0" % (PMM[i], PMC[m]) for i, m in enumerate([0, 1, 3]) if PMM[i])
PMFLT = """    li   t1, 11
    beq  t0, t1, sysc
    li   t1, 5
    beq  t0, t1, pmbad
    li   t1, 7
    beq  t0, t1, pmbad"""
PMPAGE = """    slli t2, t1, 25         # no page can have this address: too many bits in the tag
    srai t2, t2, 25
    bne  t1, t2, pmbad"""
PMBAD = "pmbad:                      # masking on again; if it is on, step over the instruction\n    li   t1, %d << 32\n    li   t2, -1\n" % PMM[min(EFF[0], 2)] + \
        "\n".join("    csrrs t0, %s, t1\n    and  t2, t2, t0" % PMC[m] for m in EFF) + "\n    and  t2, t2, t1\n    beq  t2, t1, skip\n    j    hret\n"
PMLBU = """    slli t2, t1, 52         # lbu x29 fetches an offset: without the load it is zero
    srli t2, t2, 52
    li   t3, 0xe83
    bne  t2, t3, 1f
    li   x29, 0
1:"""
PMIRQ = """    ld   t0, 40(sp)         # less masking or none at all
    srli t0, t0, 58
    andi t0, t0, 7
    bnez t0, 1f
    li   t0, %d << 32
    csrc %s, t0
1:""" % (T.choice([1, 3]), PMC[T.choice(EFF)])


ARM = """    li   t0, -%d
    csrw mhpmcounter3, t0
    li   t0, %d
    csrw mhpmevent3, t0""" % (OVF, EVT)
OVFIRQ = """ovf:                        # a counter has passed zero: on with the next period
    andi t0, t0, 63
    li   t1, 13
    bne  t0, t1, irq
    li   t0, 1 << 13
    csrc mip, t0
%s
    j    hret""" % ARM


def main():
    rep = {
        "CTR": CTR, "ENV": ENV, "MIE": 0x2080 if HPM else 0x80, "HPM": ARM if HPM else "", "OVF": OVFIRQ if HPM else "", "IRQ": "ovf" if HPM else "irq",
        "PMPFLT": PMPFLT if PMP else "", "PMPIRQ": PMPIRQ if PMP else "",
        "SEED": seed, "MODE": {"m": "M", "mprv": "M"}.get(KIND, "S" if S else "U") + (" (%s, PMM of U, S, M %s)" % (KIND, PMM) if PM else ""), "TICK": tick, "U": U, "PERM": R.randrange(16), "FIRST": tick % 2000,
        "MPP": {"m": 0x41800, "mprv": 0x61800}.get(KIND, 0x800 if S else 0),
        "SATP": "x0" if KIND == "bare" or KIND == "m" and T.random() < 0.5 else "t0",
        "PMM": PMON if PM else "", "PMFLT": PMFLT if PM else "", "PMPAGE": PMPAGE if PM else "", "PMLBU": PMLBU if PM else "", "PMIRQ": PMIRQ if PM else "",
        "ALIAS": "    li   t1, 0x2000000000 - 0x80000000\n    add  t0, t0, t1" if ALIAS else "",
        "ROOT": pointer("0(t0)", "l1dev") + pointer("128*8(t0)", "l1c") + pointer("64*8(t0)", "l1a") +
                "    li   t2, 256*8\n    add  t2, t2, t0\n" + pointer("0(t2)", "l1b"),
        "L1": "    la   t0, l1a\n" + pointer("0(t0)", "l0a") + "    la   t0, l1b\n" + pointer("0(t0)", "l0b") +
              "    la   t0, l1c\n" + pointer("0(t0)", "l0c"),
    }

    def fill(t):
        for k, v in rep.items():
            t = t.replace("@%s@" % k, str(v))
        return t

    print(fill(PRE))
    for i in range(5, 29):
        print("    li   x%d, %d" % (i, R.choice([R.getrandbits(64), R.getrandbits(16), R.getrandbits(32)])))
    for i in range(32):
        if R.random() < .5:
            print("    fmv.%s.x f%d, x%d" % (R.choice("ddh"), i, R.randrange(5, 29)))
        else:
            print("    fcvt.%s.l f%d, x%d" % (R.choice("sd"), i, R.randrange(5, 29)))
    print("    li   x3, %d" % tag(W1 + 2048))
    x4 = W2 + 4096 * R.randrange(NPG - 1) + 2048
    print("    li   x4, %d" % tag(W1 + 2048 if PM and T.random() < 0.4 else x4))
    print("    li   x2, %d" % tag(W1 + 4096 * R.randrange(NPG - 1) + 2048))
    print("    li   x31, %d\n    mret" % loops)
    print(fill(HANDLER).replace("skip:", PMBAD + "skip:" if PM else "skip:"))
    for _ in range(body):
        op(0)
    print("\n".join(out))
    print("    addi x31, x31, -1\n    beqz x31, 1f\n    la   x29, main\n    jr   x29")
    print("1:  li   x31, 0x7eadbeef\n    ecall\n1:  j 1b")
    del out[:]
    for i in range(NFN):
        out.append("    .p2align %d\nfn%d:" % (R.randrange(1, 5), i))
        for _ in range(R.randrange(1, 12)):
            n = len(out)
            op(3)
            if any("x1" in s.replace("x1", "x1 ", 1).split() or "la x1," in s for s in out[n:]):
                del out[n:]                   # keep the return address
        E("ret")
    print("\n".join(out))
    print("""
    .section .tohost, "aw", @progbits
    .p2align 6
    .globl tohost
tohost: .dword 0
    .p2align 6
    .globl fromhost
fromhost: .dword 0
    .data
    .p2align 6
save: .fill 8, 8, 0x1234567
    .p2align 12
data:""".replace("data:", "    .section .window, \"aw\", @progbits\ndata:" if W1 == W2 else "data:"))
    for _ in range(NPG * 4096 // 64):
        print("    .dword " + ", ".join(str(R.choice([
            R.getrandbits(64), R.getrandbits(64), 0x3ff0000000000000 | R.getrandbits(52),
            0xffffffff3f800000 | R.getrandbits(23), 0xffffffffffff0000 | R.getrandbits(16), R.getrandbits(8)])) for _ in range(8)))
    if W1 == W2:
        print("    .data")
    for t in ["root", "l1dev", "l1a", "l1b", "l1c", "l0a", "l0b", "l0c"]:
        print("%s: .fill 512, 8, 0" % t)


if __name__ == "__main__":
    main()
