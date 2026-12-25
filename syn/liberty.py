"""Reads the NLDM tables of a liberty file; used by sta.py."""
import collections, re
from bisect import bisect_right

tok = re.compile(r'"[^"]*"|[{}();:,]|[^\s{}();:,"]+')
def tokens(path):
    t = open(path).read()
    t = re.sub(r"/\*.*?\*/", " ", t, flags=re.S).replace("\\\n", " ")
    return tok.findall(t)
class G:
    __slots__ = ("k", "a", "at", "sub")
    def __init__(s, k, a): s.k, s.a, s.at, s.sub = k, a, {}, []
def parse(t):
    root = G("root", []); st = [root]; i = 0; n = len(t)
    while i < n:
        w = t[i]
        if w == "}": st.pop(); i += 1; continue
        if w == ";": i += 1; continue
        if i + 1 < n and t[i + 1] == ":":
            j = i + 2; v = []
            while t[j] not in ";}" : v.append(t[j]); j += 1
            st[-1].at[w] = " ".join(v).strip('"'); i = j; continue
        if i + 1 < n and t[i + 1] == "(":
            j = i + 2; v = []
            while t[j] != ")":
                if t[j] != ",": v.append(t[j].strip('"'))
                j += 1
            j += 1
            if j < n and t[j] == "{":
                g = G(w, v); st[-1].sub.append(g); st.append(g); i = j + 1
            else: st[-1].at.setdefault(w, v); i = j
            continue
        i += 1
    return root
def nums(v): return [float(x) for s in v for x in s.replace(",", " ").split()]
class Tab:
    __slots__ = ("x", "y", "v")
    def __init__(s, g): s.x, s.y, s.v = nums(g.at["index_1"]), nums(g.at["index_2"]), None; f = nums(g.at["values"]); m = len(s.y); s.v = [f[k * m:(k + 1) * m] for k in range(len(s.x))]
    def __call__(s, p, q):
        X, Y, V = s.x, s.y, s.v
        i = min(max(bisect_right(X, p) - 1, 0), len(X) - 2); j = min(max(bisect_right(Y, q) - 1, 0), len(Y) - 2)
        u = (p - X[i]) / (X[i + 1] - X[i]); w = (q - Y[j]) / (Y[j + 1] - Y[j])
        A, B = V[i], V[i + 1]
        return (A[j] * (1 - w) + A[j + 1] * w) * (1 - u) + (B[j] * (1 - w) + B[j + 1] * w) * u
def load(path):
    """cell name -> area, input capacitances, setup times, delay arcs, outputs with their load limits"""
    root = parse(tokens(path)); lib = next(g for g in root.sub if g.k == "library")
    cells = {}
    for c in (g for g in lib.sub if g.k == "cell"):
        d = dict(area=float(c.at.get("area", 0)), cap={}, arcs=collections.defaultdict(list), ff=any(s.k == "ff" for s in c.sub), setup={}, out=[], maxcap={})
        for p in (g for g in c.sub if g.k == "pin"):
            n = p.a[0]
            if p.at.get("direction") == "input": d["cap"][n] = float(p.at.get("capacitance", 0))
            else: d["out"].append(n); d["maxcap"][n] = float(p.at.get("max_capacitance", 1e9))
            for t in (g for g in p.sub if g.k == "timing"):
                ty = t.at.get("timing_type", "combinational"); tb = {g.k: g for g in t.sub}
                if ty == "setup_rising": d["setup"][n] = max(max(nums(g.at["values"])[3:6]) for g in t.sub)
                elif "cell_rise" in tb and ty in ("combinational", "rising_edge"):
                    d["arcs"][n].append((t.at["related_pin"], t.at.get("timing_sense", "non_unate"), ty, Tab(tb["cell_rise"]), Tab(tb["cell_fall"]), Tab(tb["rise_transition"]), Tab(tb["fall_transition"])))
        cells[c.a[0]] = d
    return cells
def load_sram(path):
    """models of the memory macros: name -> dict(inp: {pin: (capacitance, setup time)}, clk: pins, out: {pin: (clock edge, loads, delays, slews)})"""
    lib = next(g for g in parse(tokens(path)).sub if g.k == "library")
    index = {g.a[0]: nums(g.at["index_1"]) for g in lib.sub if g.k == "lu_table_template" and "index_2" not in g.at}; cells = {}
    for c in (g for g in lib.sub if g.k == "cell"):
        d = cells[c.a[0]] = dict(inp={}, clk=[], out={})
        for p in (g for g in c.sub if g.k in ("pin", "bus")):
            n = p.a[0]; cap = float(p.at.get("capacitance", 0)); T = {t.at["timing_type"]: {g.k: g for g in t.sub} for t in p.sub if t.k == "timing"}
            if p.at.get("clock") == "true": d["clk"].append(n)
            elif p.at["direction"] == "input": d["inp"][n] = (cap, max(nums(g.at["values"])[0] for g in T["setup_rising"].values()))
            else:
                e = "falling_edge" if "falling_edge" in T else "rising_edge"; t = T[e]; v = lambda k: nums(t[k].at["values"])
                x = index.get(t["cell_rise"].a[0], [0.0]); worst = lambda a, b: [max(q) for q in zip(v(a), v(b))]
                d["out"][n] = (e, x, worst("cell_rise", "cell_fall"), worst("rise_transition", "fall_transition"))
    return cells
def at_load(x, v, q):
    """value for the load q, a straight line through the loads of the table"""
    if len(x) < 2: return v[0]
    i = min(max(bisect_right(x, q) - 1, 0), len(x) - 2); return v[i] + (v[i + 1] - v[i]) * (q - x[i]) / (x[i + 1] - x[i])
