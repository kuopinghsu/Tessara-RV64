#!/usr/bin/env python3
"""Run Embench-IoT programs, compute the speed score: run_embench.py SIMULATOR "OPTIONS" BASELINE.json FOLDER... [-o RESULT.json]

A program at scale 1 does the work of about 4 million cycles of the reference platform (Cortex-M4 at 16 MHz with scale 16, times in ms
in the baseline).  So its speed per MHz against the reference is time * 1000 / cycles.  The score is the geometric mean."""
import json, math, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
arg = sys.argv[1:]
result = arg.pop(arg.index("-o") + 1) if "-o" in arg else None
arg = [a for a in arg if a != "-o"]
sim, opts, base, dirs = arg[0], arg[1].split(), json.load(open(arg[2])), arg[3:]
tag = os.path.basename(os.path.dirname(os.path.abspath(sim)))     # the logs of each simulator have their own names

def run(e):
    r = subprocess.run([sim] + opts + ["--mem", "16", "--stats", e], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    t = r.stdout.decode(errors="replace")
    open("%s.%s.log" % (e[:-4], tag), "w").write(t)
    return e, r.returncode, t

elfs = [os.path.join(d, p + ".elf") for d in dirs for p in sorted(base)]
got, bad = {}, 0
with ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))) as ex:
    for e, rc, t in ex.map(run, elfs):
        m = re.search(r"BENCH cycles (\d+) instret (\d+)", t)
        if rc or not m or "BENCH ok" not in t or ("--cosim" in opts and not re.search(r"^cosim: .*matched", t, re.M)):
            bad += 1
            print("%s FAILED (exit %d)" % (e, rc)); print("\n".join(t.splitlines()[-6:])); continue
        got[e] = int(m.group(1)), int(m.group(2))
out = {}
for d in dirs:
    r = [(p, *got[os.path.join(d, p + ".elf")]) for p in sorted(base) if os.path.join(d, p + ".elf") in got]
    print("%s\n  %-16s %10s %12s %6s %8s" % (d, "program", "cycles", "instructions", "IPC", "speed"))
    for p, c, i in r: print("  %-16s %10d %12d %6.2f %8.2f" % (p, c, i, i / c, base[p] * 1000 / c))
    if len(r) < len(base): print("  no score: only %d of %d programs" % (len(r), len(base))); continue
    lg = [math.log(base[p] * 1000 / c) for p, c, i in r]
    g = sum(lg) / len(lg); s = math.sqrt(sum((x - g) ** 2 for x in lg) / len(lg))
    print("  Embench-IoT speed score per MHz %.2f (Cortex-M4: 1.00), geometric standard deviation %.2f, range %.2f to %.2f"
          % (math.exp(g), math.exp(s), math.exp(g - s), math.exp(g + s)))
    print("  each program's own check passed%s" % (", all instructions as in Spike" if "--cosim" in opts else ""))
    out[os.path.basename(d)] = {"score": math.exp(g), "sd": math.exp(s), "programs": {p: [c, i] for p, c, i in r}}
if result: json.dump(out, open(result, "w"), indent=1)
sys.exit(1 if bad else 0)
