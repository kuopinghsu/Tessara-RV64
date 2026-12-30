#!/usr/bin/env python3
"""Static timing analysis of a flat Yosys JSON netlist with NLDM liberty tables.

usage: sta.py netlist.json lib [--sram lib] [--high ns] [--wire fF] [--paths n] [--groups n] [--match regex]
       sta.py netlist.json lib --export design.txt      writes the input of size.cpp
       sta.py netlist.json lib --sized sized.txt        timing with the result of size.cpp
       ... --sized sized.txt --json out.json            writes the sized netlist (for place and route)
Rise and fall arrival times and slews are propagated separately.  Wires are
modelled as a fixed capacitance per fanout (there is no placement).  Memory macros
have the timing of the liberty file --sram: their inputs are end points, their
outputs start points.  Most data of a macro start with the falling clock edge, --high
after the rising one: the clock is high for a fixed time, however long the period is.
Outputs of the chip are listed apart.
"""
import argparse, collections, json, re, sys
from liberty import load, load_sram, at_load

ap = argparse.ArgumentParser()
ap.add_argument("netlist"); ap.add_argument("lib")
ap.add_argument("--sram"); ap.add_argument("--high", type=float, default=0.6)
ap.add_argument("--period", help=argparse.SUPPRESS)           # of older versions, no effect
ap.add_argument("--wire", type=float, default=3.0); ap.add_argument("--paths", type=int, default=3)
ap.add_argument("--groups", type=int, default=30)
ap.add_argument("--match", default="")
ap.add_argument("--export"); ap.add_argument("--sized"); ap.add_argument("--json")
a = ap.parse_args()

cells = load(a.lib)

# ------------------------------------------------------------------- netlist
m = json.load(open(a.netlist))["modules"]; top = next((t for t in ("lv_top", "lv_core") if t in m), next(iter(m))); m = m[top]
nl = m["cells"]; name = {}
SRAM_CK = 0.04
PIN = 5.0                                                    # capacitance of an output of the chip, fF
# The macros themselves leave the netlist (MACRO).  Each of their input pins becomes a cell of its own, so that the sizing can
# put buffers in front of a group of macros.  --json restores the macros on the original nets: place and route buffers those.
sram = load_sram(a.sram) if a.sram else {}
pins = [v for d in sram.values() for v in d["inp"].values()] or [(PIN, 0.05)]
cells["SRAMPIN"] = dict(area=0.0, ff=1, cap={"A": max(c for c, _ in pins)}, setup={"A": max(t for _, t in pins)}, out=[], arcs={})
MACRO = {cn: c for cn, c in nl.items() if c["type"].startswith("lvram_")}; PORT = set(); QOUT = {}     # QOUT: net -> output of a macro
for cn, c in MACRO.items():
    if c["type"] not in sram: sys.exit("%s: no timing for the macro %s, see --sram" % (cn, c["type"]))
    d = sram[c["type"]]; del nl[cn]
    for p, bits in c["connections"].items():
        for k, b in enumerate(bits):
            if isinstance(b, str): continue
            pn = "%s.%s[%d]" % (cn, p, k)
            if p in d["inp"]: PORT.add(pn); nl[pn] = {"type": "SRAMPIN", "connections": {"A": [b]}}
            elif p in d["out"]: QOUT[b] = d["out"][p]
def macro_out(b):
    """arrival time and slew of a macro output with its present load"""
    e, x, dl, sl = QOUT[b]; q = cload[b]
    return (a.high if e == "falling_edge" else 0) + at_load(x, dl, q), at_load(x, sl, q)
cload = collections.defaultdict(float)
def set_loads():
    cload.clear()
    for c in nl.values():
        L = cells[c["type"]]
        for p, b in c["connections"].items():
            if p in L["cap"]: cload[b[0]] += L["cap"][p] + a.wire
    for p in m["ports"].values():
        if p["direction"] == "output":
            for b in set(p["bits"]): cload[b] += PIN

# exchange with size.cpp: cells and nets are numbered in the order of the netlist
def split(t):
    k = re.match(r"(.+)_X(\d+)$", t)
    return (k.group(1), int(k.group(2))) if k else (t, 1)
def number():
    nets = {}; rows = []
    net = lambda b: -1 if isinstance(b, str) else nets.setdefault(b, len(nets))
    for cn, c in nl.items():
        L = cells[c["type"]]; C = c["connections"]
        if not L["cap"]: continue                            # constants
        rows.append((cn, [net(C[p][0]) if C.get(p) else -1 for p in L["cap"]], [net(C[p][0]) if C.get(p) else -1 for p in L["out"]]))
    for p in m["ports"].values():
        for b in p["bits"]: net(b)
    for b in QOUT: net(b)
    return nets, rows
def export(path):
    nets, rows = number(); ty = {n: k for k, n in enumerate(n for n, d in cells.items() if d["cap"])}
    j = lambda v: " ".join(map(str, v))
    with open(path, "w") as f:
        f.write("%d\n" % len(ty))
        for n in ty:
            d = cells[n]; pins = list(d["cap"])
            f.write("%s %s %d %g %d %d %d\n" % ((n,) + split(n) + (d["area"], d["ff"], len(pins), len(d["out"]))))
            for p in pins: f.write("%s %g %g\n" % (p, d["cap"][p], d["setup"].get(p, -1)))
            for o in d["out"]:
                A = [x for x in d["arcs"][o] if x[0] in pins and (not d["ff"] or x[2] == "rising_edge")]
                f.write("%s %d\n" % (o, len(A)))
                for rel, sense, _, *tabs in A:
                    f.write("%d %d\n" % (pins.index(rel), {"positive_unate": 0, "negative_unate": 1}.get(sense, 2)))
                    for t in tabs: f.write("%d %d %s %s %s\n" % (len(t.x), len(t.y), j(t.x), j(t.y), " ".join(j(r) for r in t.v)))
        f.write("%d %d\n" % (len(nets), len(rows)))
        for cn, i, o in rows: f.write("%d %s %s\n" % (ty[nl[cn]["type"]], j(i), j(o)))
        set_loads()
        pi = [(nets[b], 0) for p in m["ports"].values() if p["direction"] == "input" for b in p["bits"] if not isinstance(b, str)] + [(nets[b], macro_out(b)[0]) for b in QOUT]
        po = [(nets[b], -1) for p in m["ports"].values() if p["direction"] == "output" for b in p["bits"] if not isinstance(b, str)]
        for v in (pi, po): f.write("%d\n" % len(v) + "".join("%d %g\n" % x for x in v))
        f.write("".join(name.get(b, "?").replace(" ", "_") + "\n" for b in nets))
def apply(path):
    """takes over drive strengths and buffers, and checks that nothing else has changed"""
    nets, rows = number(); inv = {k: b for b, k in nets.items()}; new = max(b for b in nets) + 1
    L = [l.split() for l in open(path)]; src = {}; bit = lambda k: inv[k] if k in inv else new + k
    for t, i, o in L[len(rows):]:
        assert split(t)[0] == "BUF"; src[int(o)] = int(i)
    def root(k):
        while k in src: k = src[k]
        return k
    n = 0
    for (cn, i, o), l in zip(rows, L):
        c = nl[cn]; v = list(map(int, l[1:])); x = v[:len(i)]
        assert split(l[0])[0] == split(c["type"])[0] and [root(k) for k in x] == i and v[len(i):] == o, "%s was changed by the sizing" % cn
        n += l[0] != c["type"]; c["type"] = l[0]
        for p, k, k0 in zip(cells[l[0]]["cap"], x, i):
            if k != k0: c["connections"][p] = [bit(k)]
    for k, (t, i, o) in enumerate(L[len(rows):]):
        nl["sizebuf%d" % k] = {"type": t, "connections": {"A": [bit(int(i))], "Z": [bit(int(o))]}}
        name[bit(int(o))] = name.get(bit(root(int(o))), "?")
    print("sizing: %d cells changed, %d buffers added, same logic" % (n, len(L) - len(rows)))
for n, d in m["netnames"].items():
    n = n[7:] if n.startswith("u_core.") else n
    for i, b in enumerate(d["bits"]):
        s = n if len(d["bits"]) == 1 else "%s[%d]" % (n, i)
        if b not in name or (name[b].startswith("$") and not n.startswith("$")) or (not n.startswith("$") and (n.count("."), len(n)) < (name[b].count("."), len(name[b].split("[")[0]))): name[b] = s
if a.export: export(a.export); sys.exit()
if a.sized: apply(a.sized)
if a.json:
    for cn in PORT: del nl[cn]
    nl.update(MACRO); json.dump({"creator": "sta.py", "modules": {top: m}}, open(a.json, "w")); sys.exit()
set_loads(); fan = collections.defaultdict(int); drv = {}; use = collections.defaultdict(list)
area = 0.0; nff = 0; kinds = collections.Counter()
for cn, c in nl.items():
    L = cells[c["type"]]; area += L["area"]; nff += L["ff"] and cn not in PORT; kinds[c["type"]] += 1
    for p, b in c["connections"].items():
        b = b[0]
        if p in L["cap"]: fan[b] += 1
        if p in L["out"]: drv[b] = (cn, p)
        elif not L["ff"]: use[b].append(cn)
AT, SL, PR = {}, {}, {}
for pn, p in m["ports"].items():
    for b in p["bits"]:
        if p["direction"] == "input" and not isinstance(b, str):
            AT[b] = (0.0, 0.0); SL[b] = (0.04, 0.04); PR[b] = (None, None)
for b in QOUT: t, x = macro_out(b); AT[b] = (t, t); SL[b] = (x, x); PR[b] = (None, None)
indeg = {}; q = []
for cn, c in nl.items():
    L = cells[c["type"]]
    if L["ff"]:
        for o in L["out"]:
            b = c["connections"].get(o); 
            if not b: continue
            b = b[0]
            for rel, sense, ty, cr, cf, tr, tf in L["arcs"][o]:
                if ty == "rising_edge":
                    AT[b] = (cr(SRAM_CK, cload[b]), cf(SRAM_CK, cload[b])); SL[b] = (tr(SRAM_CK, cload[b]), tf(SRAM_CK, cload[b])); PR[b] = (None, None)
    else: indeg[cn] = sum(1 for p, b in c["connections"].items() if p in L["cap"] and not isinstance(b[0], str) and b[0] in drv and not cells[nl[drv[b[0]][0]]["type"]]["ff"])
q = [c for c, n in indeg.items() if n == 0]; done = 0
while q:
    cn = q.pop(); c = nl[cn]; L = cells[c["type"]]; C = c["connections"]; done += 1
    for o in L["out"]:
        b = C.get(o)
        if not b: continue
        b = b[0]; ld = cload[b]; R = F = -1.0; sr = sf = 0.01; pr = pf = None
        for rel, sense, ty, cr, cf, tr, tf in L["arcs"][o]:
            i = C[rel][0]
            if i not in AT: continue
            (ar, af), (xr, xf) = AT[i], SL[i]
            for iv in ((0, 1) if sense == "negative_unate" else (1, 0) if sense == "positive_unate" else (2,)):
                pass
            er = [(ar, xr, 0)] if sense == "positive_unate" else [(af, xf, 1)] if sense == "negative_unate" else [(ar, xr, 0), (af, xf, 1)]
            ef = [(af, xf, 1)] if sense == "positive_unate" else [(ar, xr, 0)] if sense == "negative_unate" else [(ar, xr, 0), (af, xf, 1)]
            for t, s, e in er:
                d = t + cr(s, ld)
                if d > R: R, sr, pr = d, tr(s, ld), (i, e)
            for t, s, e in ef:
                d = t + cf(s, ld)
                if d > F: F, sf, pf = d, tf(s, ld), (i, e)
        if R < 0: R = F = 0.0
        AT[b] = (R, F); SL[b] = (max(sr, 0.001), max(sf, 0.001)); PR[b] = (pr, pf)
        for u in use[b]:
            indeg[u] -= 1
            if indeg[u] == 0: q.append(u)
if done != len(indeg): print("WARNING: %d cells are in combinational loops" % (len(indeg) - done))

# ----------------------------------------------------------------- endpoints
def group(n):
    n = re.sub(r"\[\d+\]$", "", n); n = re.sub(r"\[\d+\]", "", n)
    return n
ends = []
for cn, c in nl.items():
    L = cells[c["type"]]
    if not L["ff"]: continue
    b = c["connections"]["A" if cn in PORT else "D"][0]
    if b in AT:
        e = 0 if AT[b][0] > AT[b][1] else 1
        if cn in PORT: ends.append((AT[b][e] + L["setup"]["A"], cn, b, e)); continue
        o = next(c["connections"][x][0] for x in L["out"] if c["connections"].get(x))
        ends.append((AT[b][e] + L["setup"].get("D", 0.04), name.get(o, cn), b, e))
io = []
for pn, p in m["ports"].items():
    if p["direction"] != "output": continue
    for k, b in enumerate(p["bits"]):
        if b in AT:
            e = 0 if AT[b][0] > AT[b][1] else 1
            io.append((AT[b][e], pn))
def trace(b, e):
    r = []
    while b is not None:
        r.append((AT[b][e], b, e)); p = PR[b][e]
        b, e = p if p else (None, 0)
    return r[::-1]
ends.sort(reverse=True)
print("cells %d  flip-flops %d  memories %d  area %.0f um2 (%.0f kGE)" % (len(nl) - len(PORT), nff, len(MACRO), area, area / 0.798 / 1000))
w = ends[0][0]; print("minimum period %.3f ns  (%.0f MHz, no wires beyond %.0f fF per fanout)" % (w, 1000 / w, a.wire))
hist = collections.Counter(int(x[0] / 0.05) for x in ends)
print("endpoints by required period:", "  ".join("%.2f:%d" % (k * 0.05, hist[k]) for k in sorted(hist, reverse=True)[:10]))
seen = collections.OrderedDict()
for t, n, b, e in ends:
    if a.match and not re.search(a.match, n): continue
    g = group(n)
    if g in seen: seen[g][1] += 1; continue
    seen[g] = [t, 1, b, e, n]
print("\nworst endpoint groups (required period, name, start point, logic levels)")
for g, (t, k, b, e, n) in list(seen.items())[:a.groups]:
    p = trace(b, e); print("  %.3f  %-50s <- %-50s %3d" % (t, n[:50], name.get(p[0][1], "?")[:50], len(p) - 1))
for g, (t, k, b, e, n) in list(seen.items())[:a.paths]:
    print("\npath to %s, %.3f ns" % (n, t)); last = 0
    for at, x, ed in trace(b, e):
        c = nl[drv[x][0]]["type"] if x in drv else "memory" if x in QOUT else "port"
        nm = name.get(x, "?")
        print("   %6.3f %+6.3f %-11s fo %-4d %s" % (at, at - last, c, fan[x], nm if not nm.startswith("$abc") else "")); last = at
print("\nlatest outputs: " + ", ".join("%s %.2f" % (n, t) for t, n in sorted({n: t for t, n in sorted(io)}.items() and [(t, n) for n, t in {n: t for t, n in sorted(io)}.items()], reverse=True)[:6]))
