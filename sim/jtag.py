"""JTAG access to the debug module of Tessara-RV64, over the remote bitbang protocol that OpenOCD uses, too.

Tap: scans of the test access port.  Debugger: halt, resume, step, registers, memory, software breakpoints."""
import re, socket, struct, subprocess, threading

DATA0, DATA1, CONTROL, STATUS, HARTINFO, ABSCS, COMMAND, AUTO, PB, SBCS = 4, 5, 0x10, 0x11, 0x12, 0x16, 0x17, 0x18, 0x20, 0x38
DCSR, DPC, DSCR0 = 0x7b0, 0x7b1, 0x7b2
CAUSE = {1: "ebreak", 3: "halt request", 4: "step", 5: "halt after reset"}
M64 = (1 << 64) - 1


class Tap:
    def __init__(self, port):
        self.s = socket.create_connection(("127.0.0.1", port)); self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.out = bytearray(); self.ir = None; self.reset()

    def flush(self):
        if self.out: self.s.sendall(self.out); self.out.clear()

    def bits(self, n):
        self.flush(); b = b""
        while len(b) < n:
            r = self.s.recv(n - len(b))
            if not r: raise EOFError("the simulation has ended")
            b += r
        return sum((c & 1) << i for i, c in enumerate(b))

    def clk(self, tms, tdi=0, read=False):
        v = tms << 1 | tdi
        self.out.append(48 + v)
        if read: self.out += b"R"
        self.out.append(52 + v)

    def reset(self):
        for _ in range(5): self.clk(1)
        self.clk(0); self.ir = None

    def scan(self, sel_ir, v, n, read):                        # from idle to idle
        for t in ([1, 1, 0, 0] if sel_ir else [1, 0, 0]): self.clk(t)
        for i in range(n): self.clk(int(i == n - 1), v >> i & 1, read)
        self.clk(1); self.clk(0)
        return self.bits(n) if read else None

    def dr(self, ir, v, n, read=True):
        if self.ir != ir: self.scan(True, ir, 5, False); self.ir = ir
        return self.scan(False, v, n, read)

    def idle(self, cycles):                                    # core cycles, for a simulation that waits for its debugger
        self.out += b"b" * max(1, cycles // 5)
        if len(self.out) > 60000: self.flush()

    def close(self): self.out += b"Q"; self.flush(); self.s.close()


class DebugError(Exception): pass


class Debugger:
    def __init__(self, port):
        self.t = Tap(port); self.bp = {}; self.stepping = False

    # ---- debug module interface
    def wr(self, a, v): self.t.dr(0x11, a << 34 | (v & 0xffffffff) << 2 | 2, 41, False)

    def rd(self, a):
        self.t.dr(0x11, a << 34 | 1, 41, False); r = self.t.dr(0x11, 0, 41)
        if r & 3 or r >> 34 != a: raise DebugError("DMI read of %#x: %#x" % (a, r))
        return r >> 2 & 0xffffffff

    def wait(self, f, what, n=2000):
        for _ in range(n):
            if f(): return
            self.t.idle(200)
        raise DebugError("no " + what)

    def command(self, c):                                      # returns the error code and clears it
        self.wr(COMMAND, c); r = self.rd(ABSCS)
        while r >> 12 & 1: r = self.rd(ABSCS)
        e = r >> 8 & 7
        if e: self.wr(ABSCS, 7 << 8)
        return e

    def ok(self, c):
        e = self.command(c)
        if e: raise DebugError("abstract command %#x: error %d" % (c, e))

    # ---- run control
    def attach(self): self.wr(CONTROL, 0); self.wr(CONTROL, 1); return self.rd(STATUS)
    def halted(self): return bool(self.rd(STATUS) & 1 << 9)

    def halt(self):
        self.wr(CONTROL, 1 << 31 | 1); self.wait(self.halted, "halt"); self.wr(CONTROL, 1); return self.cause()

    def cause(self): return self.reg(DCSR) >> 6 & 7

    def resume(self):
        if self.stepping: self.reg(DCSR, self.reg(DCSR) & ~4); self.stepping = False
        self.go()

    def go(self):
        self.wr(CONTROL, 1 << 30 | 1)
        if not self.rd(STATUS) & 1 << 17: raise DebugError("resume is not acknowledged")

    def step(self):
        if not self.stepping: self.reg(DCSR, self.reg(DCSR) | 4); self.stepping = True    # the bit stays until resume()
        self.go(); self.wait(self.halted, "end of the step"); return self.reg(DPC)

    # ---- registers: CSR number, 0x1000 + x, 0x1020 + f
    def reg(self, n, v=None, size=3):
        if v is None:
            # the scans overlap: every one brings the result of the one before
            c = size << 20 | 1 << 17 | n; T = self.t; self.wr(COMMAND, c); T.dr(0x11, ABSCS << 34 | 1, 41, False)
            r = [T.dr(0x11, a << 34 | o, 41) >> 2 & 0xffffffff for a, o in (((DATA0, 1), (DATA1, 1), (0, 0)) if size == 3 else ((DATA0, 1), (0, 0)))]
            if r[0] & 0x1700:                                  # was still busy, or an error
                while self.rd(ABSCS) >> 12 & 1: pass
                e = self.rd(ABSCS) >> 8 & 7; self.wr(ABSCS, 7 << 8)
                if not r[0] >> 12 & 1 or e > 1: raise DebugError("register %#x: error %d" % (n, e))
                r[1:] = [self.rd(DATA0), self.rd(DATA1)]
            return r[1] | r[2] << 32 if size == 3 else r[1]
        self.wr(DATA0, v)
        if size == 3: self.wr(DATA1, v >> 32)
        self.ok(size << 20 | 1 << 17 | 1 << 16 | n)

    def x(self, n, v=None): return self.reg(0x1000 + n, v)
    def f(self, n, v=None): return self.reg(0x1020 + n, v)

    # ---- program buffer
    def program(self, *w):
        for i, v in enumerate(list(w) + [0x00100073] * (len(w) < 4)): self.wr(PB + i, v)

    def execute(self): return self.command(1 << 18)

    # ---- memory: s0 has the address, s1 the data
    def mem(self, a, v=None, size=8):
        s0, s1 = self.x(8), self.x(9); k = {1: 0, 2: 1, 4: 2, 8: 3}[size]; self.x(8, a)
        if v is None: self.program(9 << 7 | k << 12 | 8 << 15 | 0x03)
        else: self.x(9, v); self.program(9 << 20 | 8 << 15 | k << 12 | 0x23)
        e = self.execute(); r = self.x(9) & (1 << 8 * size) - 1; self.x(8, s0); self.x(9, s1)
        if e: raise DebugError("memory access at %#x: error %d" % (a, e))
        return r

    def block(self, a, n):                                     # n doublewords, read as fast as possible: autoexec
        s0, s1 = self.x(8), self.x(9); self.x(8, a)
        self.program(0x00043483, 0x00840413, 0x7b449073)       # ld s1,0(s0); addi s0,s0,8; csrw ddata,s1
        self.ok(1 << 18); self.wr(AUTO, 2); r = []             # reading data1 starts the next one
        for i in range(n):
            if i == n - 1: self.wr(AUTO, 0)
            lo = self.rd(DATA0); r.append(lo | self.rd(DATA1) << 32)
        if self.rd(ABSCS) >> 8 & 7: raise DebugError("block read")
        self.x(8, s0); self.x(9, s1); return r

    # ---- software breakpoints
    def fence_i(self):
        self.program(0x0000100f)
        if self.execute(): raise DebugError("fence.i")

    def set_bp(self, a):
        old = self.mem(a, size=2); self.bp[a] = old; self.mem(a, 0x9002, 2); self.fence_i()

    def clear_bp(self, a): self.mem(a, self.bp.pop(a), 2); self.fence_i()


class Sim:
    """A simulation with its debugger attached; symbols of the program in sym"""
    last = {}                                                  # of every thread

    def __init__(self, sim, elf, opts=(), wait=True):
        self.p = subprocess.Popen([sim, "--jtag", "0"] + (["--jtag-wait"] if wait else []) + list(opts) + [elf], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.log = ""; Sim.last[threading.get_ident()] = self
        while True:
            l = self.p.stdout.readline()
            if not l: raise SystemExit("the simulation does not start:\n" + self.log)
            self.log += l; m = re.search(r"remote bitbang on port (\d+)", l)
            if m: break
        self.sym = symbols(elf); self.d = Debugger(int(m.group(1)))

    def finish(self):                                          # without a debugger the program runs to its end
        try: self.d.t.close()
        except OSError: pass
        self.log += self.p.stdout.read(); self.p.wait(); return self.p.returncode


def symbols(elf):
    b = open(elf, "rb").read(); sh, = struct.unpack_from("<Q", b, 40); n, = struct.unpack_from("<H", b, 60); r = {}
    for i in range(n):
        o = sh + 64 * i; typ, = struct.unpack_from("<I", b, o + 4)
        if typ != 2: continue
        off, size, link = struct.unpack_from("<QQI", b, o + 24); st, = struct.unpack_from("<Q", b, sh + 64 * link + 24)
        for k in range(off, off + size, 24):
            nm, = struct.unpack_from("<I", b, k); v, = struct.unpack_from("<Q", b, k + 8); e = b.index(b"\0", st + nm)
            r[b[st + nm:e].decode()] = v
    return r
