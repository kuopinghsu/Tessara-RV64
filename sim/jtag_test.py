#!/usr/bin/env python3
"""Tests of the debug module over JTAG.  usage: jtag_test.py simulator directory-of-the-programs [random program ...]

Every test starts a simulation of its own.  Where it is possible Spike runs in lockstep, in debug mode as well."""
import os, random, sys, threading
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from jtag import *
SIM, OUT = sys.argv[1], sys.argv[2]
JTAG = OUT + "/jtag.elf"
COSIM = ["--cosim", "--mem", "16", "--max", "30000000"]


def eq(a, b, what):
    if a != b: raise AssertionError("%s: %s, expected %s" % (what, hex(a) if isinstance(a, int) else a, hex(b) if isinstance(b, int) else b))

def end(s, want=0):
    rc = s.finish()
    if rc != want: raise AssertionError("simulation ended with %d:\n%s" % (rc, s.log[-1500:]))

def t_transport():
    """TAP, registers of the debug module, error codes"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; t = d.t
    eq(t.scan(False, 0, 32, True), 0x16464001, "IDCODE after reset")
    eq(t.dr(1, 0, 32), 0x16464001, "IDCODE"); eq(t.dr(0x10, 0, 32), 0x1071, "DTMCS")
    eq(t.dr(0x1f, 0x5a5a5, 21) >> 1, 0x5a5a5, "BYPASS")
    eq(d.rd(CONTROL), 0, "dmcontrol while inactive")
    st = d.attach(); eq(st & 0xfff, 0xca3, "dmstatus"); eq(st >> 18 & 3, 3, "havereset")
    d.wr(CONTROL, 1 << 28 | 1); eq(d.rd(STATUS) >> 18 & 3, 0, "havereset acknowledged")
    d.wr(CONTROL, 0x03ffffc1); eq(d.rd(CONTROL), 1, "hartsel is always 0")
    eq(d.rd(HARTINFO), 0x2017b4, "hartinfo"); eq(d.rd(ABSCS), 4 << 24 | 2, "abstractcs"); eq(d.rd(SBCS), 0, "sbcs")
    eq(d.command(3 << 20 | 1 << 17 | 0x1008), 4, "command while running")
    d.halt()
    for i in range(4): d.wr(PB + i, 0x11111111 * (i + 5))
    for i in range(4): eq(d.rd(PB + i), 0x11111111 * (i + 5), "progbuf")
    eq(d.command(1 << 24), 2, "quick access"); eq(d.command(4 << 20 | 1 << 17 | 0x1008), 2, "128 bits"); eq(d.command(3 << 20 | 1 << 17 | 0xc000), 2, "register number")
    eq(d.command(3 << 20 | 1 << 17 | 0x5c0), 3, "CSR that does not exist"); eq(d.command(3 << 20 | 1 << 17 | 1 << 16 | 0xf11), 3, "write of a read-only CSR")
    d.wr(COMMAND, 4 << 20 | 1 << 17 | 0x1008); d.wr(COMMAND, 3 << 20 | 1 << 17 | 0x1009); eq(d.rd(ABSCS) >> 8 & 7, 2, "the first error stays"); d.wr(ABSCS, 7 << 8)
    # a test access port reset in the middle of a scan changes nothing
    for b in (1, 0, 0, 0, 0): t.clk(b, 1)
    t.reset(); eq(d.rd(PB + 1), 0x66666666, "progbuf after a reset of the TAP")
    t.out += b"tr"; t.ir = None; t.clk(0); eq(d.rd(PB + 2), 0x77777777, "progbuf after TRST")
    d.mem(s.sym["go_flag"], 1); wfi(s); end(s)

def wfi(s):                                                    # the program waits there for the debugger
    d = s.d; d.reg(DPC); d.resume(); d.t.idle(3000); d.halt(); eq(d.reg(DPC), s.sym["wfi_next"], "halt in WFI"); d.resume()

def t_registers():
    """integer, floating-point and control registers, 32 and 64 bits"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; d.attach(); d.t.idle(6000); eq(d.halt(), 3, "cause")
    eq(d.x(9), 0x1234567890abcdef, "s1"); eq(d.x(31), 0x31313131, "x31"); eq(d.x(0), 0, "x0"); eq(d.x(8), s.sym["data"], "s0")
    eq(d.reg(0x1009, size=2), 0x90abcdef, "s1, 32 bits")
    eq(d.f(1), 0x3ff8000000000000, "f1"); eq(d.f(31), 0xc002000000000000, "f31")
    old = [d.x(i) for i in range(32)]; r = random.Random(1); new = [0] + [r.getrandbits(64) for _ in range(31)]
    for i in range(32): d.x(i, new[i] if i else 5)
    for i in range(32): eq(d.x(i), new[i], "x%d" % i)
    fo = [d.f(i) for i in range(32)]; fn = [r.getrandbits(64) for _ in range(32)]
    for i in range(32): d.f(i, fn[i])
    for i in range(32): eq(d.f(i), fn[i], "f%d" % i)
    d.reg(0x1025, 0x3f800000, 2); eq(d.f(5), 0xffffffff3f800000, "single is boxed"); d.reg(0x1007, 0x80000001, 2); eq(d.x(7), 0xffffffff80000001, "32 bits")
    for i in range(32): eq(d.x(i), new[i] if i != 7 else 0xffffffff80000001, "x%d after the accesses to f" % i)
    for i in range(32): d.x(i, old[i]); d.f(i, fo[i])
    eq(d.reg(0x301), 0x800000000014112f, "misa"); eq(d.reg(DCSR) & 0xf0000003, 0x40000003, "dcsr"); eq(d.reg(DCSR) >> 6 & 7, 3, "cause")
    d.reg(0x340, 0xfeedface12345678); eq(d.reg(0x340), 0xfeedface12345678, "mscratch")
    for i in (0, 1): d.reg(DSCR0 + i, 0x1111 << i); eq(d.reg(DSCR0 + i), 0x1111 << i, "dscratch")
    a = d.reg(0xb00), d.reg(0xb02); d.t.idle(5000); eq((d.reg(0xb00), d.reg(0xb02)), a, "counters stand still")
    # without the FPU an access to f fails, and s0 survives
    m = d.reg(0x300); d.reg(0x300, m & ~0x6000); eq(d.command(3 << 20 | 1 << 17 | 0x1021), 3, "f1 with FS off"); eq(d.x(8), old[8], "s0"); d.reg(0x300, m)
    d.mem(s.sym["go_flag"], 1); wfi(s); end(s)

def t_memory():
    """program buffer: loads, stores, exceptions, autoexec; MPRV; pointer masking"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; S = s.sym; d.attach(); d.t.idle(6000); d.halt(); pc = d.reg(DPC)
    eq(d.mem(S["data"]), 0x1122334455667788, "load"); eq(d.mem(S["data"] + 9, size=1), 0xff, "byte") ; eq(d.mem(S["data"] + 2, size=2), 0x5566, "half")
    for k, (z, v) in enumerate(((8, 0x0123456789abcdef), (4, 0x89abcdef), (2, 0xbeef), (1, 0x5a))):
        d.mem(S["block"] + 512 + 8 * k, v, z); eq(d.mem(S["block"] + 512 + 8 * k, size=z), v, "store and load")
    eq(d.block(S["block"], 32), [i * 0x0101010101010101 for i in range(32)], "block read")
    c = [d.reg(n) for n in (0x341, 0x342, 0x343, 0x300)]; s0 = d.x(8)
    try: d.mem(0x70000000 << 4); raise AssertionError("load from nowhere works")
    except DebugError as e: assert "error 3" in str(e), e
    eq([d.reg(n) for n in (0x341, 0x342, 0x343, 0x300)], c, "an exception in debug mode leaves mepc, mcause, mtval, mstatus"); eq(d.x(8), s0, "s0"); eq(d.reg(DPC), pc, "dpc")
    d.program(0); eq(d.execute(), 3, "illegal instruction"); d.program(0x30200073); eq(d.execute(), 3, "mret in debug mode")
    d.program(0x13, 0x13, 0x13, 0x13); eq(d.execute(), 0, "full program buffer ends with an ebreak")
    d.program(0x10500073); eq(d.execute(), 0, "wfi in debug mode")
    # MPRV with MPP = U: only counts with dcsr.mprven; U mode cannot read if the PMP is closed
    m = d.reg(0x300); q = d.reg(0x3a0); d.reg(0x3a0, 0); d.reg(0x300, m & ~0x1800 | 1 << 17); eq(d.mem(S["data"]), 0x1122334455667788, "MPRV is ignored")
    x = d.x(8); d.x(8, S["data"]); d.reg(DCSR, d.reg(DCSR) | 1 << 4); d.program(0x00043483); eq(d.execute(), 3, "MPRV with mprven")
    # pointer masking: the setting of M mode, with mprven that of the mode in MPP
    def tagged(tag):
        d.x(8, S["data"] ^ tag << 48); d.x(9, 0); e = d.execute(); return "error %d" % e if e else d.x(9)
    d.reg(0x3a0, q)
    for mm, um, dbg, usr in (0, 0, 0, 0), (2, 0, 0xfe00, 0), (3, 2, 0xffff, 0xfe00), (0, 3, 0, 0xffff):
        d.reg(0x747, mm << 32); d.reg(0x10a, um << 32); eq(d.reg(0x747), mm << 32, "mseccfg"); eq(d.reg(0x10a), um << 32, "senvcfg")
        for prven, may in (0, dbg), (1 << 4, usr):
            d.reg(DCSR, d.reg(DCSR) & ~(1 << 4) | prven)
            for t in 0, 0x8000, 0x0200, 0x00ff, 0xa5a5: eq(tagged(t), "error 3" if t & ~may else 0x1122334455667788, "load with the tag %#x" % t)
    d.reg(0x747, 0); d.reg(0x10a, 0)
    d.reg(DCSR, d.reg(DCSR) & ~(1 << 4)); d.x(8, x); d.x(9, 0x1234567890abcdef); d.reg(0x300, m)
    d.mem(S["go_flag"], 1); wfi(s); end(s)

def t_steps():
    """single steps through every kind of instruction, breakpoints, privilege modes"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; S = s.sym; d.attach(); d.t.idle(6000); d.halt()
    d.reg(DCSR, d.reg(DCSR) | 0xb000); a = S["func"], S["seq"]
    for b in a: d.set_bp(b)
    d.mem(S["go_flag"], 1); d.resume(); d.wait(d.halted, "breakpoint")
    eq(d.cause(), 1, "cause"); eq(d.reg(DPC), S["func"], "breakpoint in func"); eq(d.x(10), 5, "a0"); eq(d.x(1), S["after_func"], "ra")
    d.clear_bp(S["func"]); eq(d.step(), S["func"] + (2 if d.mem(S["func"], size=2) & 3 != 3 else 4), "step"); eq(d.cause(), 4, "cause"); eq(d.x(10), 10, "a0 after the step")
    d.resume(); d.wait(d.halted, "breakpoint"); eq(d.reg(DPC), S["seq"], "breakpoint at seq"); d.clear_bp(S["seq"]); n = 0; seen = set()
    while d.reg(DPC) != S["seq_end"]:
        d.step(); n += 1; eq(d.cause(), 4, "cause"); seen.add(d.reg(DPC))
        if n > 80: raise AssertionError("seq has no end")
    assert S["trap"] in seen, "the step over ecall does not stop at the handler"
    eq(d.x(29), 50, "t4"); eq(d.f(2), 0xbfe8000000000000, "f2"); eq(d.step(), S["wfi_next"], "step over WFI")
    while d.reg(DCSR) & 3 == 3: d.step()
    eq(d.reg(DPC), S["smode"], "mret"); eq(d.reg(DCSR) & 3, 1, "S mode")
    d.set_bp(S["umode"]); d.resume(); d.wait(d.halted, "breakpoint"); eq(d.reg(DPC), S["umode"], "umode"); eq((d.cause(), d.reg(DCSR) & 3), (1, 0), "U mode"); d.clear_bp(S["umode"])
    eq(d.mem(S["data"]), 0x1122334455667788, "memory from U mode"); d.step(); eq(d.x(21), 1, "s5")
    # without ebreaku the program gets the exception itself: the handler skips the instruction, so repair s5
    b = S["umode"] + 4 if d.mem(S["umode"], size=2) & 3 == 3 else S["umode"] + 2; eq(d.reg(DPC), b, "dpc")
    d.reg(DCSR, d.reg(DCSR) & ~0x1000); d.set_bp(b); eq(d.step(), S["trap"], "ebreak without ebreaku"); eq(d.reg(0x342), 3, "mcause"); d.clear_bp(b); d.reg(DPC, b); d.reg(DCSR, d.reg(DCSR) & ~3)
    k = 0
    while d.reg(DPC) != S["uend"]:
        d.step(); k += 1
        if k > 20: raise AssertionError("uend is not reached")
    eq(d.reg(DCSR) & 3, 3, "M mode")
    for i in range(8): d.resume(); d.t.idle(5 * (i + 1)); eq(d.halt(), 3, "cause")
    d.resume(); end(s)

def t_interrupts():
    """steps with interrupts pending: masked without stepie, taken with it"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; S = s.sym; d.attach(); d.t.idle(6000); d.halt(); d.reg(DCSR, d.reg(DCSR) & ~0x800)
    d.mem(0x02000000, 1, 4); d.reg(0x304, 8); d.reg(0x300, d.reg(0x300) | 8); d.t.idle(600)
    for _ in range(5): assert d.step() != S["trap"], "interrupt during a step"
    d.reg(DCSR, d.reg(DCSR) | 0x800); eq(d.step(), S["trap"], "interrupt with stepie"); eq(d.reg(0x342), 1 << 63 | 3, "mcause")
    d.mem(0x02000000, 0, 4); d.reg(DPC, d.reg(0x341)); d.reg(0x304, 0); d.mem(S["go_flag"], 1); wfi(s); end(s)

def t_reset():
    """ndmreset, halt after reset"""
    s = Sim(SIM, JTAG, ["--mem", "16", "--max", "30000000"]); d = s.d; S = s.sym; d.attach(); d.wr(CONTROL, 1 << 28 | 1); d.t.idle(6000); d.halt()
    d.wr(PB, 0x12345678); d.wr(CONTROL, 3); st = d.rd(STATUS); eq(st >> 8 & 0xff, 0x30, "in reset: unavailable"); eq(st >> 24 & 1, 1, "ndmresetpending"); eq(d.rd(CONTROL), 3, "dmcontrol")
    d.wr(CONTROL, 1); eq(d.rd(STATUS) >> 18 & 3, 3, "havereset"); eq(d.rd(PB), 0x12345678, "the debug module is not reset"); d.t.idle(3000); eq(d.halted(), False, "runs after the reset")
    d.wr(CONTROL, 1 << 3 | 1); d.wr(CONTROL, 3); d.wr(CONTROL, 1); d.wait(d.halted, "halt after reset"); eq(d.cause(), 5, "cause"); eq(d.reg(DPC), S["_start"], "dpc"); eq(d.reg(DCSR) & 3, 3, "M mode")
    d.wr(CONTROL, 1 << 2 | 1); d.wr(CONTROL, 1 << 31 | 3); d.wr(CONTROL, 1 << 31 | 1); d.wait(d.halted, "halt"); d.wr(CONTROL, 1); eq(d.cause(), 3, "cause"); eq(d.reg(DPC), S["_start"], "dpc")
    d.wr(CONTROL, 3); d.wr(CONTROL, 1); d.t.idle(3000); eq(d.halted(), False, "clrresethaltreq")
    # the devices are reset as well, also an interrupt that is claimed and not completed
    d.halt()
    def claim():
        for a, v, z in (0x0c000028, 1, 4), (0x0c002000, 1 << 10, 4), (0x10000001, 2, 1): d.mem(a, v, z)
        return d.mem(0x0c200004, size=4)
    eq(claim(), 10, "interrupt of the UART"); eq(d.mem(0x0c200004, size=4), 0, "claimed"); d.wr(CONTROL, 1 << 31 | 3); d.wr(CONTROL, 1 << 31 | 1); d.wait(d.halted, "halt"); d.wr(CONTROL, 1)
    eq([d.mem(a, size=z) for a, z in ((0x0c000028, 4), (0x0c002000, 4), (0x10000001, 1))], [0, 0, 0], "PLIC and UART after the reset"); eq(claim(), 10, "interrupt after the reset"); d.mem(0x10000001, 0, 1); d.mem(0x0c200004, 10, 4)
    d.resume(); d.t.idle(3000)
    d.halt(); d.mem(S["go_flag"], 1); wfi(s); end(s)

def t_width():
    """transfers of 32 and 64 bits before a program buffer that uses the data register: only the transfer is 32 bits wide"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; d.attach(); d.t.idle(6000); d.halt(); W = 1 << 16; X = 1 << 18 | 1 << 17
    old = [d.x(i) for i in (9, 10, 11)]; f3 = d.f(3); d.x(9, 0x0123456789abcdef)
    def cmd(z, op, d0, d1): d.wr(DATA0, d0); d.wr(DATA1, d1); eq(d.command(z << 20 | X | op), 0, "command"); return d.rd(DATA1) << 32 | d.rd(DATA0)
    for z, ext in ((2, 0xffffffff80000005), (3, 0x7780000005)):
        d.program(0x7b449073); eq(cmd(z, W | 0x100a, 0x80000005, 0x77), 0x0123456789abcdef, "ddata written by the program"); eq(d.x(10), ext, "a0")
        d.program(0x7b4025f3); eq(cmd(z, W | 0x100a, 0x80000005, 0x77), 0x7780000005, "data registers"); eq(d.x(11), 0x7780000005, "ddata read by the program"); eq(d.x(10), ext, "a0")
        d.program(0x7b4025f3, 0x7b449073); eq(cmd(z, 0x1009, 1, 0x77), 0x0123456789abcdef, "ddata read and written"); eq(d.x(11), 0x7789abcdef if z == 2 else 0x0123456789abcdef, "ddata after the transfer")
        d.program(0x7b449073); eq(cmd(z, W | 0x1023, 0x80000005, 0x77), 0x0123456789abcdef, "after a write of f3"); eq(d.f(3), 0xffffffff80000005 if z == 2 else 0x7780000005, "f3")
        eq(cmd(z, W | 0x340, 0x80000005, 0x77), 0x0123456789abcdef, "after a write of a CSR"); eq(d.reg(0x340), ext, "mscratch")
    # a transfer that fails before it reaches the data register leaves nothing behind
    eq(d.command(2 << 20 | 1 << 17 | 0x5c0), 3, "CSR that does not exist"); d.wr(DATA1, 0x77); d.program(0x7b449073); eq(d.execute(), 0, "program"); eq(d.rd(DATA1), 0x01234567, "all of ddata")
    for i, v in zip((9, 10, 11), old): d.x(i, v)
    d.f(3, f3); d.mem(s.sym["go_flag"], 1); wfi(s); end(s)

def t_gated():
    """the clock is stopped in WFI: a debugger that connects then starts it"""
    s = Sim(SIM, JTAG, COSIM + ["--gate"]); d = s.d; d.attach(); d.t.idle(6000); d.halt(); d.mem(s.sym["go_flag"], 1); d.reg(DPC); d.resume()
    for k in range(3):                                         # let go, come back, with a rest in either state of the TAP
        d.wr(CONTROL, 0); d.t.idle(3000)
        if k == 2: d.t.reset(); d.t.idle(3000)
        eq(d.t.dr(1, 0, 32), 0x16464001, "IDCODE of a sleeping core"); eq(d.rd(STATUS) >> 8 & 0xff, 0x0c, "runs"); d.attach()
    eq(d.halt(), 3, "cause"); eq(d.reg(DPC), s.sym["wfi_next"], "halt in WFI"); d.resume(); end(s)
    n = int(re.search(r"clock stopped for (\d+)", s.log).group(1)); assert n > 8000, "the clock was stopped for %d cycles only" % n
    return "the clock is stopped in WFI (%d cycles): a debugger that connects then starts it" % n

def t_random(elf, seed):
    """a random program with traps and interrupts, stopped at any place; the debugger looks around, steps, and leaves no trace"""
    r = random.Random(seed); o = ["--quiet", "--seed", str(seed), "--tdiv", str(r.choice((1, 3))), "--lat", str(r.choice((1, 20, 60)))] + ["--rand"] * r.randrange(2)     # as in stress.py
    s = Sim(SIM, elf, COSIM + o); d = s.d; d.attach(); n = st = 0
    try:
        d.t.idle(r.randrange(200, 4000))
        while n < 25:
            d.halt(); n += 1
            for _ in range(r.randrange(4)):
                k = r.randrange(5); i = r.randrange(32)
                if k == 0: v = d.x(i); d.x(i, v)
                elif k == 1: d.reg(r.choice((0x300, 0x341, 0x342, 0x180, 0x105, 0x7b1)))
                elif k == 2: d.mem(0x80000000 + 8 * r.randrange(4096))
                elif k == 3 and d.reg(0x300) & 0x6000: v = d.f(i); d.f(i, v)
                elif k == 4: d.fence_i()
            for _ in range(r.randrange(6)): d.step(); st += 1
            d.resume(); d.t.idle(r.randrange(6, 3000))
    except (EOFError, ConnectionError, BrokenPipeError): pass                       # the program was faster
    end(s); m = re.search(r"(\d+) instructions matched, (\d+) traps \((\d+)", s.log)
    return "%d halts, %d steps; %s instructions, %s traps, %s interrupts" % ((n, st) + m.groups())

def t_short():
    """a little of everything, for the slow simulation of the gates; only with ONLY=short"""
    s = Sim(SIM, JTAG, COSIM); d = s.d; S = s.sym; eq(d.t.dr(1, 0, 32), 0x16464001, "IDCODE"); d.attach(); d.t.idle(1500); eq(d.halt(), 3, "cause")
    v = d.x(9); d.x(9, 0x0123456789abcdef); eq(d.x(9), 0x0123456789abcdef, "s1"); d.x(9, v); d.f(3, 0x4009000000000000); eq(d.f(3), 0x4009000000000000, "f3")
    d.mem(S["block"] + 512, 0x5aa55aa5, 4); eq(d.mem(S["block"] + 512, size=4), 0x5aa55aa5, "memory"); d.program(0); eq(d.execute(), 3, "illegal instruction")
    a = d.reg(DPC); b = d.step(); eq(d.cause(), 4, "cause"); assert a != b, "no step"; d.resume(); d.t.idle(300); eq(d.halted(), False, "runs"); d.halt()
    try: d.mem(S["tohost"], 1); d.t.idle(2000)                 # ends the simulation
    except (EOFError, ConnectionError, BrokenPipeError): pass
    end(s)

T = [(f.__name__[2:], f, ()) for f in (t_transport, t_registers, t_memory, t_steps, t_interrupts, t_reset, t_width, t_gated)]
T += [("random " + os.path.basename(e), t_random, (e, i)) for i, e in enumerate(sys.argv[3:])]
if os.environ.get("ONLY") == "short": T = [("short", t_short, ())]
elif os.environ.get("ONLY"): T = [t for t in T if t[0] in os.environ["ONLY"].split(",")]
def run(t):
    try: r = t[1](*t[2]); return t[0], True, r or t[1].__doc__
    except Exception as e:
        m = "%s: %s" % (type(e).__name__, e); s = Sim.last.pop(threading.get_ident(), None)
        if s: s.finish(); m += "\n" + s.log[-1500:]
        return t[0], False, m
bad = 0
with ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))) as ex:
    for n, ok, m in ex.map(run, T): bad += not ok; print("%-22s %s  %s" % (n, "ok  " if ok else "FAIL", m), flush=True)
print("passed %d of %d debugger tests" % (len(T) - bad, len(T))); sys.exit(bad > 0)
