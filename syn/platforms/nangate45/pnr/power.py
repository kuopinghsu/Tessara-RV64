"""usage: syn/platforms/nangate45/pnr/power.py layout-dir activity.txt [db]       (ISSUE and PERIOD_PS as for pnr.sh; db: limits.odb)
Power of a layout while a program runs -> power.txt and power.json in the layout's directory.

activity.txt comes from the gate simulation: GATES_ACTIVITY=file:first:cycles, see sim/gate/dpi.cpp.  It has the names of the synthesis.
The layout has short numbers for them, given by Yosys in the order of the sorted names; sized.json and netlist.v of the step netlist
have the same cells.  Types and the names of all nets that have one are compared, so a wrong pair does not stay unnoticed.
OpenROAD computes the cells and wires (power.tcl), the memories get their energy per access from syn/memory/openram/lib/energy.txt.
Zero-delay simulation has no glitches: the power of the logic is somewhat higher in reality."""
import json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__)); LIB = os.environ.get("SRAM") or os.path.join(HERE, "../../../memory/openram/lib")


def pairs(d):
    """[layout name or None, synthesis name], and the memories {synthesis name: type}"""
    J = json.load(open(d + "/sized.json"))["modules"]["lv_top"]; C = J["cells"]; name = {}
    for n, v in J["netnames"].items():
        if n.startswith("$") or v.get("hide_name"): continue
        for k, b in enumerate(v["bits"]):
            if isinstance(b, int): name.setdefault(b, set()).add(n.lstrip("\\") + ("[%d]" % (k + v.get("offset", 0)) if len(v["bits"]) > 1 else ""))
    V, cur = [], None
    for l in open(d + "/netlist.v"):
        m = re.match(r"  ([A-Za-z]\w*) (\\\S+|\w+) +\($", l)
        if m and m[1] not in ("module", "wire", "input", "output", "assign"): cur = (m[1], m[2].lstrip("\\"), {}); V.append(cur); continue
        m = re.match(r"    \.(\w+)\((.*?)\),?$", l)
        if m and cur: cur[2][m[1]] = m[2].strip().lstrip("\\").replace(" ", "")
    V = [v for v in V if not v[0].startswith("LOGIC")]                 # tie cells come with the step netlist
    L = sorted(C, key=lambda n: (n if n[0] == "$" else "\\" + n.lstrip("\\")).encode()); good = 0
    # Yosys has left out the gates that nobody reads, and those that only such gates read
    isout = lambda s, q: q.startswith("dout") if C[s]["type"].startswith("lvram_") else q in ("CO", "S") if C[s]["type"][:2] in ("FA", "HA") else q in ("Z", "ZN", "Q", "QN")
    pins = lambda s, o: [b for q, v in C[s]["connections"].items() if isout(s, q) == o for b in v]
    used, drv, dead = {}, {b: s for s in L for b in pins(s, True)}, set()
    for b in [b for v in J["ports"].values() if v["direction"] == "output" for b in v["bits"]] + [b for s in L for b in pins(s, False)]: used[b] = used.get(b, 0) + 1
    new = [s for s in L if not any(used.get(b) for b in pins(s, True))]
    while new:
        s = new.pop(); dead.add(s)
        for b in pins(s, False):
            used[b] -= 1
            if not used[b] and b in drv and drv[b] not in dead and not any(used.get(x) for x in pins(drv[b], True)): new.append(drv[b])
    if dead: print("%d gates that nobody reads are not in the layout" % len(dead)); L = [s for s in L if s not in dead]
    if len(L) != len(V): sys.exit("ERROR: %d cells in sized.json, %d in netlist.v" % (len(L), len(V)))
    for (t, n, p), s in zip(V, L):
        if C[s]["type"] != t: sys.exit("ERROR: %s is a %s, %s a %s" % (n, t, s, C[s]["type"]))
        for pin, net in p.items():
            b = C[s]["connections"].get(pin, [])
            if len(b) != 1 or b[0] not in name or re.match(r"_\d+_$", net) or "{" in net or "'" in net: continue
            if net not in name[b[0]]: sys.exit("ERROR: pin %s of %s: net %s, but %s in the synthesis" % (pin, n, net, sorted(name[b[0]])[0]))
            good += 1
    print("%d cells, the same net at %d pins with a name" % (len(L), good))
    return [(n, s.lstrip("\\")) for (t, n, p), s in zip(V, L)] + [(None, s.lstrip("\\")) for s in dead], {s.lstrip("\\"): C[s]["type"] for s in L if C[s]["type"].startswith("lvram_")}


def main():
    d, act = os.path.abspath(sys.argv[1]), sys.argv[2]; db = sys.argv[3] if len(sys.argv) > 3 else "limits.odb"
    period = float(os.environ.get("PERIOD_PS", "1667")) * 1e-3
    P, mem = pairs(d); short = {s: n for n, s in P}; length, n, port = 1, 0, {}
    with open(d + "/activity.txt", "w") as f:
        for l in open(act):
            w = l.rstrip("\n").split(" ")
            if w[0] == "cycles": length = int(w[1])
            if len(w) != 4: f.write(l); continue
            if w[2] not in short: sys.exit("ERROR: %s is not in this layout: the activity belongs to another netlist" % w[2])
            if short[w[2]] is None: continue
            if re.match(r"(csb|web)\d\[0\]$", w[3]): port[w[2], w[3][:4]] = 1 - int(w[1]) / length      # both are on when 0
            f.write("%s %s %s %s\n" % (w[0], w[1], short[w[2]], w[3])); n += 1
    print("%d outputs with activity in %d cycles" % (n, length), flush=True)
    r = subprocess.run(["bash", HERE + "/or.sh", "power.tcl", d], env=dict(os.environ, OPTS="db %s act activity.txt" % db), stdout=open(d + "/power.log", "w"), stderr=subprocess.STDOUT)
    log = open(d + "/power.log").read()
    if r.returncode or "power done" not in log: sys.exit("ERROR: see %s/power.log" % d)
    group = {m[1]: float(m[2]) * 1e3 for m in re.finditer(r"^(Sequential|Combinational|Clock|Total) +\S+ +\S+ +\S+ +(\S+)", log, re.M)}
    E = {l.split()[0]: [float(x) for x in l.split()[1:]] for l in open(LIB + "/energy.txt") if l[0] != "#"}; by = {}
    for c, t in mem.items():
        on = lambda p: port.get((c, p), 0.0)
        if (c, "csb1") in port: w, r = on("csb0"), on("csb1")          # one port writes, one reads
        else: w = min(on("web0"), on("csb0")); r = on("csb0") - w
        ew, er, ei = E[t]; x = by.setdefault(t, [0, 0.0, 0.0, 0.0])
        x[0] += 1; x[1] += w; x[2] += r; x[3] += (ei + w * (ew - ei) + r * (er - ei)) / period
    out = dict(mhz=1e3 / period, cells=group["Sequential"] + group["Combinational"], clock=group["Clock"], memories=sum(x[3] for x in by.values()), by=by, cycles=length)
    out["total"] = out["cells"] + out["clock"] + out["memories"]; json.dump(out, open(d + "/power.json", "w"), indent=1)
    with open(d + "/power.txt", "w") as f:
        f.write("power at %.0f MHz over %d cycles, mW\n" % (out["mhz"], length))
        for k, v in (("flip-flops and logic", "cells"), ("clock tree", "clock"), ("memories", "memories"), ("total", "total")): f.write("  %-22s %8.1f\n" % (k, out[v]))
        f.write("memories: number, writes and reads per cycle together, mW\n")
        for t, x in sorted(by.items()): f.write("  %-14s %3d %7.3f %7.3f %8.1f\n" % (t, *x))
    print(open(d + "/power.txt").read(), end="")


main()
