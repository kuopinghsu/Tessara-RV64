#!/usr/bin/env python3
"""Synthesis flow, runs inside the tessara-rv64-tools container.

  1. read the elaborated lv_top (elab.il from synth.sh, one module per set of parameters)
  2. map every module in its own Yosys process; results are cached by content;
     the memory macros are black boxes and stay as they are
  3. join and flatten the netlists for timing analysis
"""
import hashlib, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
OUT, LIB, PS, JOBS = "/out", "/lib45/NangateOpenCellLibrary_typical.lib", sys.argv[1], int(sys.argv[2])
CACHE = OUT + "/cache"; os.makedirs(CACHE, exist_ok=True)
MAP = """
opt_expr; opt_clean; peepopt; opt_clean; wreduce; opt_clean
alumacc; share; opt -fast; memory -nomap; opt_clean; memory_map
opt -fast -full; techmap; opt -fast
dfflegalize -cell $_DFF_P_ 01 -cell $_DFF_PN0_ 01 -cell $_DFF_PN1_ 01
opt -fast; dfflibmap -liberty {lib}; opt -fast
abc -liberty {lib} -D {ps} -constr {out}/abc.constr -script {out}/map.abc
opt_clean -purge
"""
# Mapping: depth reduction, choices + area-flow mapping, then balanced buffering and gate sizing.
# (The default script of Yosys leaves ripple carries and chains of buffers; 'buffer -c' does too on nets with hundreds of loads.)
ABC = os.environ.get("ABC") or "&get -n\n&st\n&if -g -K 6\n&dch\n&nf\n&put\nunbuffer\nbuffer -N 16\nupsize -c\ndnsize -c\n"
open(OUT + "/map.abc", "w").write(ABC); open(OUT + "/map_mul.abc", "w").write(ABC.replace("&dch\n", ""))
MAP += "# " + hashlib.sha1(ABC.encode()).hexdigest() + "\n"
# the integer multiplier is mapped as Booth recoded arrays, without choices:
# they take too long in its XOR trees
MAP_MUL = MAP.replace("alumacc;", "booth; opt -fast; alumacc;").replace("map.abc", "map_mul.abc")
def script(n): return MAP_MUL if n == "\\lv_mul" else MAP
def yosys(script, log):
    p = OUT + "/" + log
    open(p + ".ys", "w").write(script)
    r = subprocess.run(["yosys", "-q", "-l", p + ".log", p + ".ys"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode: sys.exit("yosys failed, see %s.log in the output directory\n%s" % (log, r.stdout.decode()[-1500:]))
    return r.stdout.decode()

t0 = time.time()
# Yosys takes the wrong bits from mem[i][a:b] when the elements of mem do not start at bit 0
for m in re.finditer(r"\nmodule (\w+)(.*?)\nendmodule", open(OUT + "/lv_top.v").read(), re.S):
    for n in re.findall(r"\breg (?:signed )?\[[^\]]*:(?!0\])[^\]]*\] (\w+) \[", m.group(2)):
        if re.search(r"\b%s\[[^\]\[]*(?:\[[^\]]*\])?[^\]\[]*\]\[" % n, m.group(2)):
            sys.exit("%s: bits of an element of the array %s, read the whole element into a wire first" % (m.group(1), n))
text = open(OUT + "/elab.il").read()
mods = {}
for m in re.finditer(r"^(?:attribute [^\n]*\n)*module (\S+)\n.*?^end\n", text, re.S | re.M): mods[m.group(1)] = m.group(0)
box = {n: mods.pop(n) for n in list(mods) if re.search(r"^attribute \\blackbox 1$", mods[n], re.M)}
print("%d modules, %d macros" % (len(mods), len(box)), flush=True)

def ports(body):
    """interface-only version of a module, used where it is instantiated"""
    head = body.split("\n")
    keep = [l for l in head if re.match(r"^module ", l)]
    w = [l for l in head if re.match(r"^  wire .*(input|output) \d+", l)]
    return "attribute \\blackbox 1\n" + keep[0] + "\n" + "\n".join(w) + "\nend\n"
def one(n):
    body = mods[n]; subs = sorted({m for m in re.findall(r"^  cell (\S+) ", body, re.M) if m in mods or m in box})
    il = body + "".join(ports(mods.get(s) or box[s]) for s in subs)
    h = hashlib.sha1((il + script(n) + PS).encode()).hexdigest()[:16]; res = "%s/%s.il" % (CACHE, h)
    t = time.time(); hit = os.path.exists(res)
    if not hit:
        open("%s/%s.in.il" % (CACHE, h), "w").write(il)
        yosys("read_rtlil %s/%s.in.il\n%s\nselect -module %s\nwrite_rtlil -selected %s.tmp\n" % (CACHE, h, script(n).format(lib=LIB, ps=PS, out=OUT), n, res), "cache/" + h)
        os.rename(res + ".tmp", res)
        print("  %-60s %5.0f s" % (n[:60], time.time() - t), flush=True)
    return res
order = sorted(mods, key=lambda n: -len(mods[n]))
with ThreadPoolExecutor(JOBS) as ex: files = list(ex.map(one, order))
open(OUT + "/macros.il", "w").write("".join(ports(box[n]) for n in sorted(box)))
yosys("".join("read_rtlil %s\n" % f for f in files + [OUT + "/macros.il"]) + "read_liberty -lib %s\nhierarchy -check -top lv_top\ntee -o %s/stat.txt stat -liberty %s\nflatten\nopt_clean -purge\nwrite_json %s/netlist.json\n" % (LIB, OUT, LIB, OUT), "join")
print("synthesis finished in %.0f s" % (time.time() - t0))
