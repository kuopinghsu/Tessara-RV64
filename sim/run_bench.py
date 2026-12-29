#!/usr/bin/env python3
"""Run the bare-metal benchmarks in parallel and print one line for each, with --events also what has happened to the slots of dispatch."""
import os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
sim, out, opts, names = sys.argv[1], sys.argv[2], sys.argv[3].split(), sys.argv[4:]

def run(n):
    r = subprocess.run([sim] + opts + ["--mem", "16", "--stats", "--max", "60000000", "%s/%s.elf" % (out, n)],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    t = r.stdout.decode(errors="replace")
    open("%s/%s.log" % (out, n), "w").write(t)
    return n, r.returncode, t

def stat(t, name):
    m = re.search(re.escape(name) + r"\s+(\d+)", t)
    return int(m.group(1)) if m else 0

bad = 0
print("%-11s %10s %10s %6s   %s" % ("benchmark", "cycles", "instret", "IPC", "whole program: mispredicts, D$ misses, I$ misses per 1000 instructions"))
with ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))) as ex:
    for n, rc, t in ex.map(run, names):
        m = re.search(r"BENCH cycles (\d+) instret (\d+)", t)
        if rc or "BENCH ok" not in t:
            bad += 1
            print("%-11s FAILED (exit %d), see %s/%s.log" % (n, rc, out, n)); print("\n".join(t.splitlines()[:6])); continue
        if n in ("latency", "membw", "capacity"):
            print("\n" + "\n".join(l for l in t.splitlines() if l.startswith("  ") and ("(cycles)" in l or "per cycle" in l or "/cycle)" in l or "cycles per" in l))); continue
        c, i = (int(x) for x in m.groups()) if m else (0, 0)
        mm = re.search(r"C0: (\d+) instructions\s+C0: (\d+) cycles", t)       # mm times itself
        if mm: i, c = (int(x) for x in mm.groups())
        total = int(re.search(r"instructions (\d+) IPC", t).group(1))
        k = 1000.0 / total
        x = ""
        if n == "dhrystone":
            m = re.search(r"Dhrystones per Second:\s+(\d+)", t)
            if m: x = "  %.2f DMIPS/MHz" % (int(m.group(1)) / 1757.0)
        print("%-11s %10d %10d %6.2f   %5.1f %5.1f %5.1f%s" % (n, c, i, i / c if c else 0, stat(t, "mispredicts") * k, stat(t, "D$ misses") * k, stat(t, "I$ misses") * k, x))
        if "--events" in opts:                                    # where the slots of dispatch have gone (docs/performance-counters.md)
            e = {m.group(1): int(m.group(2)) for m in re.finditer(r"^ +\d+ ([A-Z]\w+) +(\d+) .*/kinst", t, re.M)}
            print("%-11s slots: %s" % ("", ", ".join("%s %.1f %%" % (w, 100.0 * e[v] / e["SLOTS"]) for w, v in (
                ("used", "SLOTS_DISP"), ("front end", "SLOTS_FE"), ("new start", "SLOTS_REC"), ("back end", "SLOTS_BE"), ("of it memory", "SLOTS_MEM")))))
sys.exit(1 if bad else 0)
