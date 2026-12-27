#!/usr/bin/env python3
"""usage: char.py macro dir [period ns] [high time ns] [load fF] [energy]          runs in the container tessara-rv64-openram
Circuit simulation of a macro with ngspice: typical corner, 1.1 V, 25 C, like the cell library.

The netlist of OpenRAM has no wires.  The bit cell array gets them here: 0.2 fF and 3.6 Ohm per um along word and bit lines
(metal2/metal3 at minimum width).  To keep the simulation short, only cells in the two rows used and in the columns of the
first and the last data bit stay; these four lines have their full load.  Control lines across the array and the wires to
the output pins count as capacitors.
Writes a pattern to the first row and its inverse to the last one, then reads both.  Reported per read, for the first
and last data bit: value correct at the end of the cycle; time from the rising clock edge until the data stay valid; how
long they remain after the next rising edge; slew of the output between 30 and 70 %, as in the cell library.
Margin: the sense amplifiers may start when the clock is low and the replica bit line, seen through its delay chain, has fallen.  The
chain has to forget the cycle before while the clock is still high, otherwise they start at once, on equal bit lines.
energy: the bit lines of all columns get their load, and two idle cycles follow.  Reported: energy per write, read and idle cycle, each
the second of two, where all data bits change."""
import sys, re, os, subprocess, json, math, hashlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from macros import MACROS
CW, RW, VDD = 0.2, 3.6, 1.1                                              # fF/um, Ohm/um
CELL = {"cell_1rw": (0.705, 1.3425), "cell_2rw": (1.075, 1.4375)}        # width, height in um, replaced by the size in the GDS file
MODELS = "/openram/technology/freepdk45/models/tran_models/models_nom"
SEG = 16                                                                 # cells per RC segment

def digest(f):
    """of a netlist without comments and without the order of the subcircuits, which changes from run to run: tells whether a
    simulation belongs to the present macro"""
    t = "\n".join(" ".join(l.split()) for l in open(f) if l.strip() and l[0] != "*").replace("\n+", " ")
    return hashlib.sha256("\n".join(sorted(re.split(r"(?im)^(?=\.subckt )", t))).encode()).hexdigest()[:16]

def gds_size(cell):
    d = open("/openram/technology/freepdk45/gds_lib/%s.gds" % cell, "rb").read(); i = 0; lay = 0; xy = []; un = 1e-3
    while i + 4 <= len(d):
        n = int.from_bytes(d[i:i + 2], "big"); t = d[i + 2]
        if n < 4: break
        if t == 0x0D: lay = int.from_bytes(d[i + 4:i + 6], "big")
        if t == 0x03: e = d[i + 4:i + 12]; un = (-1 if e[0] & 128 else 1) * int.from_bytes(e[1:], "big") / 2 ** 56 * 16 ** ((e[0] & 127) - 64)
        if t == 0x10 and lay == 239: v = [int.from_bytes(d[k:k + 4], "big", signed=True) for k in range(i + 4, i + n, 4)]; xy.append((max(v[::2]) - min(v[::2]), max(v[1::2]) - min(v[1::2])))
        i += n
    return (xy[0][0] * un, xy[0][1] * un) if xy else CELL[cell]

def prepare(name, path, full=False):
    words, bits, ws, ports, wpr = MACROS[name]; rows = words // wpr; cols = bits * wpr
    cell = "cell_1rw" if ports == "1rw" else "cell_2rw"; w, h = gds_size(cell)
    keep_c = {0, (bits - 1) * wpr}; keep_r = {0, rows - 1}
    text = open("%s/%s.sp" % (path, name)).read().replace("\n+", " "); out = []; cur = None; done = 0
    res = {}
    # rows of dummy cells next to the array, all word lines off: only the used columns matter
    dummy_row = {q[1]: "_c%d " % (cols - 1) in q[2] for q in re.finditer(r"(?s)\.SUBCKT (\w+_dummy_array(?:_\d+)?) (.*?)\.ENDS", text)}
    def seg(net, i, n, far):                                             # net name of segment i of n; far: driven from the other end
        k = (n - 1 - i if far else i) // SEG
        return net if k == 0 else "%s_s%d" % (net, k)
    for l in text.split("\n"):
        p = l.split()
        if not p or p[0].startswith("*"): continue
        if p[0].lower() == ".subckt": cur = p[1]
        m = re.match(r"Xbit_r(\d+)_c(\d+)$", p[0]) if cur == name + "_bitcell_array" else None
        if m:
            r, c = int(m[1]), int(m[2]); done += 1
            if r not in keep_r and c not in keep_c: continue
            p0 = p[0]
            for i, net in enumerate(p[1:-1], 1):
                q = re.match(r"(bl|br|wl)_(\d+)_(\d+)$", net)
                if q and q[1] == "wl" and r in keep_r:
                    p[i] = seg(net, c, cols, q[2] == "1"); res[net] = (cols - 1) // SEG, w
                if q and q[1] != "wl" and c in keep_c:
                    p[i] = seg(net, r, rows, q[2] == "1"); res[net] = (rows - 1) // SEG, h
            l = " ".join(p)
            if c not in keep_c:                                          # only the load of the word lines
                l = ""
                for net in p[1:-1]:
                    if re.match(r"wl", net): out.append("M%s_%s %s gnd %s gnd NMOS_VTG W=%dn L=50n" % (p0, net, "gnd", net, 270 if cell == "cell_1rw" or net.startswith("wl_0") else 360)); out.append("C%s_%s %s gnd %.3ff" % (p0, net, net, CW * w))
        m = re.match(r"Xbit_r(\d+)_c(\d+)$", p[0]) if re.match(name + r"_dummy_array(_\d+)?$", cur or "") else None
        if m and dummy_row.get(cur) and int(m[2]) not in keep_c: continue
        if p[0].lower() == ".ends" and cur == name + "_bitcell_array":
            for net in header if full else []:                           # the bit lines without cells: wire and the closed transistors of all rows
                q = re.match(r"(bl|br)_(\d+)_(\d+)$", net)
                if q and int(q[3]) not in keep_c:
                    n = rows - len(keep_r); out.append("Cb_%s %s gnd %.2ff" % (net, net, CW * h * n))
                    out.append("Mb_%s %s gnd gnd gnd NMOS_VTG W=%dn L=50n M=%d" % (net, net, 270 if cell == "cell_1rw" or q[2] == "0" else 360, n))
            for net, (k, um) in res.items():
                for s in range(k): out.append("R%s_%d %s %s %.1f" % (net, s, net if s == 0 else "%s_s%d" % (net, s), "%s_s%d" % (net, s + 1), RW * um * SEG))
        if p[0].lower() == ".ends" and cur in (cell, "replica_" + cell, "dummy_" + cell):
            a = [x.lower() for x in header]
            for x in header:
                if re.match(r"(bl|br)", x.lower()): out.append("Cw_%s %s gnd %.3ff" % (x, x, CW * h))
                if re.match(r"wl", x.lower()): out.append("Cw_%s %s gnd %.3ff" % (x, x, CW * w))
            if cur == cell: out.append("Casym Q gnd 0.02f")               # no cell starts in the middle between 0 and 1
        if p[0].lower() == ".subckt": header = p[2:]
        out.append(l)
    assert done == rows * cols, "%d bit cells instead of %d" % (done, rows * cols)
    txt = "\n".join(out) + "\n"
    pins = re.search(r"(?im)^\.subckt %s (.*)$" % name, txt)[1].split()
    ctl = re.findall(r"(?m)^Xcontrol\d (.*)$", txt); nets = sorted({n for l in ctl for n in l.split() if re.match(r"(s_en|p_en_bar|w_en|wl_en)\d", n)})
    extra = "".join("Cw_%s %s gnd %.1ff\n" % (n, n, CW * (rows * h if n.startswith("wl_en") else cols * w)) for n in nets)
    i = txt.index(".SUBCKT %s " % name); j = txt.index(".ENDS", i); txt = txt[:j] + extra + txt[j:]
    return txt, pins, dict(rows=rows, cols=cols, w=w, h=h)

def run(name, path, T, H, load, tag="", energy=False):
    words, bits, ws, ports, wpr = MACROS[name]; ab = int(math.log2(words)); txt, pins, g = prepare(name, path, energy)
    d = "%s/char" % path; os.makedirs(d, exist_ok=True); f = "%s/%s%s_%g_%g_%g%s" % (d, "energy_" * energy, name, T, H, load, tag)      # export.py takes the timing from name_*.json
    open(f + ".net", "w").write(txt)
    A, B = 0, words - wpr; pat = lambda inv: [(i & 1) ^ inv for i in range(bits)]
    seq = [("w", A, 0), ("w", B, 1), ("r", A, 0), ("r", B, 1)] + [("n", A, 0)] * 2 * energy
    t0, tr, su = 1.0, 0.03, 0.10                                         # inputs change 0.1 ns before the clock edge and 0.1 ns after it
    end = t0 + len(seq) * T + 0.6 * T
    def pwl(v, dflt):                                                    # v: value per cycle, inverted outside of the valid window: worst case
        s = [(0, dflt)]
        for k, x in enumerate(v):
            c = t0 + k * T; x = dflt if x is None else x; s += [(c - su, 1 - x if k and v[k - 1] is not None else s[-1][1]), (c - su + tr, x), (c + su, x), (c + su + tr, x)]
        q = [(t, y * VDD) for t, y in s]; o = []; last = -1
        for t, y in q: t = max(t, last + 1e-4); o.append("%.4fn %.3f" % (t, y)); last = t
        return "PWL(%s)" % " ".join(o)
    node = lambda p: p.replace("[", "_").replace("]", "")
    src = ["Vdd vdd 0 %g" % VDD]; w = [x[0] == "w" for x in seq]; r = [x[0] == "r" for x in seq]
    clk = "PULSE(0 %g %.4fn %gn %gn %.4fn %.4fn)" % (VDD, t0 - tr / 2, tr, tr, H - tr, T)
    n1 = "0" if ports == "1rw" else "1"
    for p in pins:
        m = re.match(r"(\w+?)(\d)(?:\[(\d+)\])?$", p)
        if p in ("vdd", "gnd"): continue
        kind, port, i = m[1], m[2], int(m[3] or 0); mine = [a or b for a, b in zip(w, r)] if ports == "1rw" else w if port == "0" else r
        if kind == "clk": s = clk
        elif kind == "csb": s = pwl([0 if x else 1 for x in mine], 1)
        elif kind == "web": s = pwl([0 if x else 1 for x in w], 1)
        elif kind == "wmask": s = pwl([1 for x in w], 1)
        elif kind == "addr": s = pwl([(x[1] >> i) & 1 if y else None for x, y in zip(seq, mine)], 0)
        elif kind == "din": s = pwl([pat(x[2])[i] if y else None for x, y in zip(seq, w)], 0)
        elif kind == "dout": src.append("Cl%d %s 0 %gf" % (i, node(p), load)); continue
        else: raise SystemExit("unknown pin " + p)
        src.append("V%s %s 0 %s" % (node(p), node(p), s))
    o = ["dout%s_%d" % (n1, i) for i in (0, bits - 1)]
    ctl = ["xtop.xcontrol%s.%s" % (n1, x) for x in ("rbl_bl_delay", "gated_clk_bar")]
    deck = ["* %s" % name, ".include %s/PMOS_VTG.inc" % MODELS, ".include %s/NMOS_VTG.inc" % MODELS, ".include %s.net" % f, ".temp 25",
            "Xtop %s %s" % (" ".join("0" if p == "gnd" else node(p) for p in pins), name)] + src + [
            ".options method=gear reltol=4e-3 abstol=1e-11 vntol=2e-5 gmin=1e-11 klu", ".tran 5p %.3fn uic" % end,
            ".control", "set num_threads=2", "save %s i(vdd)" % " ".join("v(%s)" % x for x in o + ctl), "run", "set wr_singlescale", "wrdata %s.dat %s i(vdd) %s" % (f, " ".join("v(%s)" % x for x in o), " ".join("v(%s)" % x for x in ctl)), "quit", ".endc", ".end"]
    open(f + ".sp", "w").write("\n".join(deck) + "\n")
    p = subprocess.run(["ngspice", "-b", f + ".sp"], capture_output=True, text=True); open(f + ".out", "w").write(p.stdout + p.stderr)
    if not os.path.exists(f + ".dat"): print(p.stdout[-1500:], p.stderr[-1500:]); raise SystemExit("no result")
    D = [list(map(float, l.split())) for l in open(f + ".dat") if l.strip() and l.split()[0][0] in "0123456789"]
    tm = [x[0] * 1e9 for x in D]; res = []
    def at(t, k):
        import bisect
        j = bisect.bisect_left(tm, t); j = min(max(j, 1), len(tm) - 1); a = (t - tm[j - 1]) / (tm[j] - tm[j - 1]); return D[j - 1][k] + a * (D[j][k] - D[j - 1][k])
    def slew(j, k):                                                      # time between 30 and 70 % around sample j
        lo, hi = 0.3 * VDD, 0.7 * VDD; a, b = j, j + 1
        while a > 0 and lo < D[a][k] < hi: a -= 1
        while b < len(D) - 1 and lo < D[b][k] < hi: b += 1
        up = D[b][k] > D[a][k]; x = lambda i, v: tm[i] + (tm[i + 1] - tm[i]) * (v - D[i][k]) / (D[i + 1][k] - D[i][k])
        return x(b - 1, hi if up else lo) - x(a, lo if up else hi)
    margin = []
    for c, (op, ad, inv) in enumerate(seq):
        if op != "r": continue
        t1 = t0 + c * T; t2 = t1 + T
        low = next(t for t, x in zip(tm, D) if t > t1 + H / 2 and x[5] > VDD / 2)                       # the clock is low
        margin.append(low - next((tm[j] for j in range(len(tm) - 1, 0, -1) if t1 - T / 2 < tm[j] <= low and D[j][4] > VDD / 2), t1))
        for k, i in enumerate((0, bits - 1), 1):
            want = pat(inv)[i]; good = lambda v: (v > VDD / 2) == bool(want)
            ok = (at(t2, k) > 0.9 * VDD) if want else (at(t2, k) < 0.1 * VDD); ta = sl = None
            for j in range(len(tm) - 1, 0, -1):
                if t1 < tm[j] <= t2 and not good(D[j][k]): ta = tm[j] - t1; sl = slew(j, k) if ok else None; break
            th = next((tm[j] - t2 for j in range(len(tm)) if tm[j] > t2 and not good(D[j][k])), None)
            res.append(dict(cycle=c, bit=i, want=want, ok=ok, valid=ta if ta is not None else 0.0, stays=th, slew=sl))
    pj = lambda a, b: sum((D[j][3] + D[j - 1][3]) / 2 * (tm[j] - tm[j - 1]) for j in range(1, len(tm)) if a < tm[j] <= b) * -VDD * 1000    # pJ
    each = [pj(t0 + c * T - su, t0 + (c + 1) * T - su) for c in range(len(seq))]
    out = dict(macro=name, netlist=digest("%s/%s.sp" % (path, name)), T=T, H=H, load=load, **g, reads=res, ok=all(x["ok"] for x in res) and min(margin) > 0, access=max(x["valid"] for x in res), slew=max((x["slew"] for x in res if x["slew"]), default=None),
               margin=min(margin), stays=min((x["stays"] for x in res if x["stays"] is not None), default=None), pj_per_cycle=pj(t0, tm[-1]) / len(seq))
    if energy: out.update(pj_write=each[1], pj_read=each[3], pj_idle=each[5])
    json.dump(out, open(f + ".json", "w"), indent=1); return out

if __name__ == "__main__":
    a = [x for x in sys.argv if x != "energy"]; T, H, L = (float(x) for x in (a[3:] + ["1.667", "0.833", "10"][len(a) - 3:]))
    r = run(a[1], a[2], T, H, L, energy="energy" in sys.argv)
    print("%-13s %dx%d cells  period %.3f high %.3f load %g fF: %s, data valid %.3f ns after the rising edge (%.3f after the falling), stay %s ns into the next cycle, margin of the sense amplifier %.3f ns" %
          (r["macro"], r["rows"], r["cols"], T, H, L, "reads correct" if r["ok"] else "WRONG DATA", r["access"], r["access"] - H, "%.3f" % r["stays"] if r["stays"] is not None else "-", r["margin"]))
    for x in r["reads"]: print("   cycle %d bit %3d want %d %s valid %.3f stays %s" % (x["cycle"], x["bit"], x["want"], "ok " if x["ok"] else "BAD", x["valid"], x["stays"]))
    if "pj_read" in r: print("   energy per cycle: write %.1f, read %.1f, idle %.2f pJ" % (r["pj_write"], r["pj_read"], r["pj_idle"]))
