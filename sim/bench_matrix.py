#!/usr/bin/env python3
"""Measure the benchmarks on many configurations of the core and write the tables of docs/benchmarks.md.

usage: bench_matrix.py run [NAME ...]     build and measure what is missing or older than its simulator (NAME: such as i4_b2048_q16_s8)
       bench_matrix.py list               configurations of the matrix
       bench_matrix.py ddr5               measure the three default cores with DDR5 memory, for some clocks of the core
       bench_matrix.py ramulator          the same with the DDR5 controller of Ramulator 2, for 2 issues and two clocks
       bench_matrix.py doc                replace the tables between the markers in docs/benchmarks.md

BUILDS=n simulators are compiled and JOBS=n programs run at the same time.  Results: build/matrix/<configuration>.json, logs beside them.
MAKEARGS is given to make, for example MAKEARGS="RTLD=rtl4 SIMD=sim4" or MAKEARGS="DC=16"; other folders and other sizes
of the data cache have their own simulators, and results in build/matrix_rtl4_sim4 and build/matrix_d16.
"""
import json, os, re, subprocess, sys, threading
from concurrent.futures import ThreadPoolExecutor
ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
ARGS = os.environ.get("MAKEARGS", "").split()
DIRS = dict(a.split("=", 1) for a in ARGS if a.startswith(("RTLD=", "SIMD=")))
VAR = "".join("_" + DIRS[k].replace("/", "-") for k, d in (("RTLD", "rtl"), ("SIMD", "sim")) if DIRS.get(k, d) != d)      # as in the Makefile
DC = "".join("_d" + a[3:] for a in ARGS if a.startswith("DC="))
OUT, DOC = ROOT + "/build/matrix" + DC + VAR, ROOT + "/docs/benchmarks.md"
WIDTHS = (1, 2, 4)
SWEEP = {"btb": (0, 128, 256, 512, 1024, 2048, 4096), "sq": (4, 8, 16, 32), "sb": (0, 2, 4, 8, 16), "rob": (8, 16, 32, 64, 128, 256)}   # entries, one structure at a time; 0: left out
DEF = {1: (1024, 16, 8, 32, 1), 2: (1024, 16, 8, 64, 1), 4: (2048, 16, 8, 128, 1)}   # defaults of lv_pkg.sv: BTB, store queue, store buffer, reorder buffer, out of order
KERNELS = "dhrystone median multiply qsort rsort towers vvadd memcpy mm spmv".split()
PROGS = {"coremark_o2": "coremark/coremark_o2_10", "coremark_o3": "coremark/coremark_o3_10"}
PROGS.update({k: "bench/" + k for k in KERNELS + ["latency", "capacity"]})
DDR = {"600 MHz": "4800B,clk=600,model=own", "1 GHz": "4800B,clk=1000,model=own", "2 GHz": "4800B,clk=2000,model=own", "3 GHz": "4800B,clk=3000,model=own"}    # clock of the core: parameters of sim/ddr5.h
RAM = {m + ", Ramulator": DDR[m].replace("model=own", "model=ramulator") for m in ("600 MHz", "2 GHz")}; MEM = {**DDR, **RAM}
os.environ.pop("LV_DDR5", None)                                    # the matrix itself uses the fixed latency
CRC = {"seedcrc": "e9f5", "crclist": "e714", "crcmatrix": "1fd7", "crcstate": "8e3a"}

def conf(w, i, v):                                                   # width w, structure i with v entries, the others as usual
    d = list(DEF[w]); d[i] = v
    return (w,) + tuple(d)

def inorder(w, v=None): return (w,) + DEF[w][:3] + (v or DEF[w][3], 0)

def matrix():
    c = []
    for w in WIDTHS:
        c.append((w,) + DEF[w])
        for i, vals in enumerate(SWEEP.values()): c += [conf(w, i, v) for v in vals if v != DEF[w][i] and not (i == 1 and v < 2 * w)]
        c.append((w, 0, DEF[w][1], 0) + DEF[w][3:])                    # neither BTB nor store buffer
        c += [inorder(w, v) for v in SWEEP["rob"]]
    return c

def name(c): return "i%d_b%d_q%d_s%d" % c[:4] + ("_r%d" % c[4] if c[4] != DEF[c[0]][3] else "") + ("" if c[5] else "_o0")

def progs(c): return [p for p in PROGS if c[5] or c[4] == DEF[c[0]][3] or p.startswith("coremark")]     # other ROB sizes in order: only CoreMark

def build(c, ram=False):
    sim = "%s/build/obj_fast_%s%s%s%s_m/Vtb_top" % (ROOT, name(c), DC, "_ram" * ram, VAR)
    # the SRAM models start with zeros, so that a run can be repeated exactly
    r = subprocess.run(["make", "-s", "sim", "FAST=1", "ISSUE=%d" % c[0], "BTB=%d" % c[1], "SQ=%d" % c[2], "SB=%d" % c[3], "TAG=_m", "JOBS=3"] + (c[4] != DEF[c[0]][3]) * ["ROB=%d" % c[4]] + (1 - c[5]) * ["OOO=0"] + ram * ["RAMULATOR=1"] + [
                        "DEFS=+define+LV_SRAM_INIT=1\\'b0"] + ARGS, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode: raise SystemExit("%s: build failed\n%s" % (name(c), r.stdout.decode(errors="replace")[:1500]))
    return sim

def ddr_name(c, m): return name(c) + "_ddr" + re.search(r"clk=(\d+)", MEM[m])[1] + "_ram" * (m in RAM)

def measure(sim, c, p, m=None):                                      # m: with DDR5 memory
    r = subprocess.run([sim, "--mem", "16", "--stats", "--max", "60000000"] + (["--ddr5", MEM[m]] if m else []) + ["%s/build/%s.elf" % (ROOT, PROGS[p])], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    t = r.stdout.decode(errors="replace")
    open("%s/%s_%s.log" % (OUT, ddr_name(c, m) if m else name(c), p), "w").write(t)
    if r.returncode: raise RuntimeError("%s %s failed (exit %d)" % (name(c), p, r.returncode))
    return parse(t, c, p)

def parse(t, c, p):                                                  # the results in the output of one run
    if "BENCH ok" not in t: raise RuntimeError("%s %s failed" % (name(c), p))
    d = {}
    if p.startswith("coremark"):
        for k, v in CRC.items():
            if not re.search(k + r"\s*: 0x" + v, t): raise RuntimeError("%s %s: wrong %s" % (name(c), p, k))
    m = re.search(r"TIMED cycles (\d+) instret (\d+)", t) or re.search(r"BENCH cycles (\d+) instret (\d+)", t)
    if m: d["cycles"], d["insts"] = int(m[1]), int(m[2])
    m = re.search(r"C0: (\d+) instructions\s+C0: (\d+) cycles", t)
    if m: d["insts"], d["cycles"] = int(m[1]), int(m[2])            # mm times itself
    if p.startswith("coremark"): d["score"] = 10 * 1e6 / d["cycles"]
    m = re.search(r"Dhrystones per Second:\s+(\d+)", t)
    if m: d["score"] = int(m[1]) / 1757.0
    m = re.search(r"read latency on the bus: mean ([\d.]+) cycles", t)
    if m: d["bus"] = float(m[1])
    for k in ("mispredicts", "decode redirects", "D$ misses", "I$ misses", "dispatch stalled"):
        m = re.search(re.escape(k) + r"\s+\d+\s+([\d.]+)/kinst", t)
        if m: d[k] = float(m[1])
    if p == "latency": d["lines"] = [(m[1].strip(), float(m[2])) for m in re.finditer(r"^  (\S.*?)\s+(\d+\.\d+)$", t, re.M)]
    if p == "capacity":
        d["branches"] = {m[1]: float(m[2]) for m in re.finditer(r"taken branches:\s+(\d+) .*? (\d+\.\d+)$", t, re.M)}
        d["stores"] = {m[1]: float(m[2]) for m in re.finditer(r"burst of\s+(\d+) .*? (\d+\.\d+)$", t, re.M)}
    return d

def run(names):
    os.makedirs(OUT, exist_ok=True)
    subprocess.check_call(["make", "-s", "bench-build"] + ["build/coremark/coremark_%s_10.elf" % f for f in ("o2", "o3") if not os.path.exists(ROOT + "/build/coremark/coremark_%s_10.elf" % f)], cwd=ROOT)
    cs = [c for c in matrix() if not names or name(c) in names]
    pool, lock, bad = ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))), threading.Lock(), []
    def one(c):
        try:
            sim, f = build(c), "%s/%s.json" % (OUT, name(c))
            elfs = [os.path.getmtime("%s/build/%s.elf" % (ROOT, e)) for e in PROGS.values()]
            if os.path.exists(f) and os.path.getmtime(f) > max([os.path.getmtime(sim)] + elfs): print(name(c), "is up to date", flush=True); return
            fs = {p: pool.submit(measure, sim, c, p) for p in progs(c)}
            res = {p: x.result() for p, x in fs.items()}
            json.dump(res, open(f, "w"), indent=1)
            print("%-22s CoreMark/MHz %.2f %.2f" % (name(c), res["coremark_o2"]["score"], res["coremark_o3"]["score"]) + ("  DMIPS/MHz %.2f" % res["dhrystone"]["score"] if "dhrystone" in res else ""), flush=True)
        except (Exception, SystemExit) as e:
            with lock: bad.append(name(c)); print(e, flush=True)
    with ThreadPoolExecutor(int(os.environ.get("BUILDS", "2"))) as ex: list(ex.map(one, cs))
    print("%d of %d configurations measured" % (len(cs) - len(bad), len(cs)))
    return bool(bad)

def ddr5(widths, mems, ram=False):
    bad = 0
    with ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))) as pool:
        for c in [(w,) + DEF[w] for w in widths]:
            sim = build(c, ram); fs = {m: {p: pool.submit(measure, sim, c, p, m) for p in PROGS if p != "capacity"} for m in mems}
            for m in mems:
                try: res = {p: x.result() for p, x in fs[m].items()}
                except RuntimeError as e: bad += 1; print(e, flush=True); continue
                json.dump(res, open("%s/%s.json" % (OUT, ddr_name(c, m)), "w"), indent=1); print("%-24s %-8s CoreMark/MHz %.2f" % (name(c), m, res["coremark_o2"]["score"]), flush=True)
    return bool(bad)

# ------------------------------------------------------------------------------------------------------------------ tables
def table(head, rows):
    return "\n".join(["| " + " | ".join(head) + " |", "|" + "|".join(["---"] + ["--:"] * (len(head) - 1)) + "|"] + ["| " + " | ".join(r) + " |" for r in rows])

def geo(v):
    p = 1.0
    for x in v: p *= x
    return p ** (1.0 / len(v))

def tables():
    R = {c: json.load(open("%s/%s.json" % (OUT, name(c)))) for c in matrix()}
    D = {w: R[(w,) + DEF[w]] for w in WIDTHS}
    ipc = lambda r, p: r[p]["insts"] / r[p]["cycles"]
    speed = lambda r, r0: geo([r0[p]["cycles"] / r[p]["cycles"] for p in KERNELS + ["coremark_o2", "coremark_o3"]])
    T = {}
    T["scores"] = table(["", "1 issue", "2 issues", "4 issues"], [
        ["CoreMark/MHz, `-O2`"] + ["%.2f" % D[w]["coremark_o2"]["score"] for w in WIDTHS],
        ["CoreMark/MHz, `-O3` and unrolling"] + ["%.2f" % D[w]["coremark_o3"]["score"] for w in WIDTHS],
        ["Dhrystone, DMIPS/MHz"] + ["%.2f" % D[w]["dhrystone"]["score"] for w in WIDTHS],
        ["Speed over all 12 programs, 2 issues = 1.00"] + ["%.2f" % speed(D[w], D[2]) for w in WIDTHS]])
    on = lambda w, b, s: R[(w, DEF[w][0] if b else 0, DEF[w][1], DEF[w][2] if s else 0) + DEF[w][3:]]
    OPT = [("BTB and store buffer", 1, 1), ("no BTB", 0, 1), ("no store buffer", 1, 0), ("neither", 0, 0)]
    for f, t in (("coremark_o2", "onoff_o2"), ("coremark_o3", "onoff_o3")):
        T[t] = table(["", "1 issue", "2 issues", "4 issues"],
            [[n] + ["%.2f" % on(w, b, s)[f]["score"] + ("" if b and s else " (%+.0f %%)" % (100 * on(w, b, s)[f]["score"] / D[w][f]["score"] - 100)) for w in WIDTHS] for n, b, s in OPT])
    T["ipc"] = table(["Program", "Instructions", "IPC, 1 issue", "2 issues", "4 issues", "Mispredicts per 1000, 2 issues", "4 issues"],
        [[p.replace("coremark_", "coremark -").replace("-o", "-O"), "{:,}".format(D[2][p]["insts"])] + ["%.2f" % ipc(D[w], p) for w in WIDTHS] + ["%.1f" % D[w][p]["mispredicts"] for w in (2, 4)] for p in list(PROGS)[:-2]])
    T["micro"] = table(["", "1 issue", "2 issues", "4 issues"],
        [[k] + ["%.2f" % D[w]["latency"]["lines"][i][1] for w in WIDTHS] for i, (k, _) in enumerate(D[2]["latency"]["lines"])])
    I = {w: R[inorder(w)] for w in WIDTHS}
    gain = lambda a, b: "%+.0f %%" % (100 * a / b - 100)
    rows = []
    for t, get in (("CoreMark/MHz, `-O2`", lambda r, w: r["coremark_o2"]["score"]), ("CoreMark/MHz, `-O3` and unrolling", lambda r, w: r["coremark_o3"]["score"]),
                   ("Dhrystone, DMIPS/MHz", lambda r, w: r["dhrystone"]["score"]), ("Speed over all 12 programs, 2 issues out of order = 1.00", lambda r, w: speed(r, D[2]))):
        rows.append([t] + [x for w in WIDTHS for x in ("%.2f" % get(I[w], w), "%.2f" % get(D[w], w), gain(get(D[w], w), get(I[w], w)))])
    T["order"] = table([""] + [x for w in WIDTHS for x in ("%d issue%s, in order" % (w, "s" * (w > 1)), "out of order", "gain")], rows)
    T["order_prog"] = table(["Program"] + [x for w in WIDTHS for x in ("IPC, %d issue%s in order" % (w, "s" * (w > 1)), "out of order", "gain")],
        [[p.replace("coremark_", "coremark -").replace("-o", "-O")] + [x for w in WIDTHS for x in ("%.2f" % ipc(I[w], p), "%.2f" % ipc(D[w], p), gain(ipc(D[w], p), ipc(I[w], p)))]
         for p in ["coremark_o2", "coremark_o3"] + KERNELS])
    T["rob_order"] = table(["Entries"] + [x for w in WIDTHS for x in ("%d issue%s, in order" % (w, "s" * (w > 1)), "out of order")],
        [[str(v)] + [("**%s**" if v == DEF[w][3] else "%s") % ("%.2f / %.2f" % (r["coremark_o2"]["score"], r["coremark_o3"]["score"])) for w in WIDTHS for r in (R[inorder(w, v)], R[conf(w, 3, v)])] for v in SWEEP["rob"]])
    bold = lambda w, i, v: "**%s**" if v == DEF[w][i] else "%s"
    for i, (t, vals) in enumerate(SWEEP.items()):
        key, unit = ("branches", "branches") if t == "btb" else ("stores", "stores")
        for met, get in (("score", lambda r, r0: "%.2f / %.2f" % (r["coremark_o2"]["score"], r["coremark_o3"]["score"])), ("speed", lambda r, r0: "%.3f" % speed(r, r0))):
            T[t + "_" + met] = table(["Entries"] + ["%d issue%s" % (w, "s" * (w > 1)) for w in WIDTHS],
                [[str(v)] + [(bold(w, i, v) % get(R[conf(w, i, v)], D[w])) if conf(w, i, v) in R else "–" for w in WIDTHS] for v in vals])
        if t == "rob": continue
        n = list(D[2]["capacity"][key])
        for w in WIDTHS:
            T["%s_cap%d" % (t, w)] = table(["Entries"] + ["%s %s" % (x, unit) for x in n],
                [[bold(w, i, v) % v] + ["%.1f" % R[conf(w, i, v)]["capacity"][key][x] for x in n] for v in vals if conf(w, i, v) in R])
    if all(os.path.exists("%s/%s.json" % (OUT, ddr_name((w,) + DEF[w], m))) for w in WIDTHS for m in DDR):
        M = {(w, m): json.load(open("%s/%s.json" % (OUT, ddr_name((w,) + DEF[w], m)))) for w in WIDTHS for m in DDR}
        head = ["", "fixed, 60 cycles"] + ["DDR5, " + m for m in DDR]; low = lambda r: dict(r["latency"]["lines"])
        T["ddr5_mem"] = table(head, [[t] + [f % low(r)[k] for r in [D[2]] + [M[(2, m)] for m in DDR]] for t, k, f in (("Load to use, memory, cycles", "load to use, memory (cycles)", "%.0f"),
            ("Reading, bytes per cycle", "memory read (bytes/cycle)", "%.2f"), ("Writing, bytes per cycle", "memory write (bytes/cycle)", "%.2f"), ("`memcpy`, bytes per cycle", "memcpy (bytes/cycle)", "%.2f"))])
        T["ddr5_speed"] = table(head, [["CoreMark/MHz `-O2`, %d issue%s" % (w, "s" * (w > 1))] + ["%.2f" % r["coremark_o2"]["score"] for r in [D[w]] + [M[(w, m)] for m in DDR]] for w in WIDTHS] +
            [["Speed over all 12 programs, %d issue%s" % (w, "s" * (w > 1))] + ["%.3f" % speed(r, D[w]) for r in [D[w]] + [M[(w, m)] for m in DDR]] for w in WIDTHS])
        T["ddr5_prog"] = table(["Program, 2 issues"] + head[1:], [[p.replace("coremark_", "coremark -").replace("-o", "-O")] + ["%.2f" % ipc(r, p) for r in [D[2]] + [M[(2, m)] for m in DDR]] for p in ["coremark_o2", "coremark_o3"] + KERNELS])
        if all(os.path.exists("%s/%s.json" % (OUT, ddr_name((2,) + DEF[2], m))) for m in RAM):
            ms = [x for m in RAM for x in (m.split(",")[0], m)]; M.update({(2, m): json.load(open("%s/%s.json" % (OUT, ddr_name((2,) + DEF[2], m)))) for m in RAM}); r2 = [M[(2, m)] for m in ms]
            T["ddr5_ram"] = table(["2 issues"] + [m if m in RAM else m + ", `ddr5.h`" for m in ms], [[t] + [f % low(r)[k] for r in r2] for t, k, f in (("Load to use, memory, cycles", "load to use, memory (cycles)", "%.1f"),
                ("Reading, bytes per cycle", "memory read (bytes/cycle)", "%.2f"), ("Writing, bytes per cycle", "memory write (bytes/cycle)", "%.2f"), ("`memcpy`, bytes per cycle", "memcpy (bytes/cycle)", "%.2f"))] +
                [["CoreMark/MHz `-O2`"] + ["%.2f" % r["coremark_o2"]["score"] for r in r2], ["Speed over all 12 programs"] + ["%.3f" % speed(r, D[2]) for r in r2]] + [["`%s`, instructions per cycle" % p] + ["%.2f" % ipc(r, p) for r in r2] for p in ("rsort", "memcpy", "spmv")])
    return T

def doc():
    s, T, used = open(DOC).read(), tables(), set()
    def sub(m):
        used.add(m[1]); return "<!-- table %s -->\n%s\n<!-- end -->" % (m[1], T[m[1]])
    s = re.sub(r"<!-- table (\w+) -->\n.*?<!-- end -->", sub, s, flags=re.S)
    open(DOC, "w").write(s)
    print("%s: %d tables; not used: %s" % (DOC, len(used), " ".join(sorted(set(T) - used)) or "-"))

if __name__ == "__main__":
    a = sys.argv[1:] or ["help"]
    if a[0] == "run": sys.exit(run(a[1:]))
    elif a[0] == "ddr5": sys.exit(ddr5(WIDTHS, DDR))
    elif a[0] == "ramulator": sys.exit(ddr5((2,), RAM, True))
    elif a[0] == "list": print("\n".join(name(c) for c in matrix()))
    elif a[0] == "doc": doc()
    else: print(__doc__)
