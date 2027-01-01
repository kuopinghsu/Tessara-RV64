#!/usr/bin/env python3
"""Run CoreMark programs, check the CRCs against the published values, print the score."""
import os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
sim, opts, elfs = sys.argv[1], sys.argv[2].split(), sys.argv[3:]
kanata = os.environ.get("KANATA") == "1"
# 2K performance run: seeds 0, 0, 0x66 and 666 bytes for each algorithm
CRC = {"seedcrc": 0xe9f5, "crclist": 0xe714, "crcmatrix": 0x1fd7, "crcstate": 0x8e3a}

def run(e):
    trace = ["--kanata", e[:-4] + ".kanata"] if kanata else []
    r = subprocess.run([sim] + opts + trace + ["--mem", "16", "--stats", e], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    t = r.stdout.decode(errors="replace")
    open(e[:-4] + ".log", "w").write(t)
    return e, r.returncode, t

bad = 0
with ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))) as ex:
    for e, rc, t in ex.map(run, elfs):
        num = lambda p, b=10: (lambda m: int(m.group(1), b) if m else None)(re.search(p, t))
        wrong = [k for k, v in CRC.items() if num(k + r"\s*: 0x([0-9a-f]+)", 16) != v]
        m = re.search(r"TIMED cycles (\d+) instret (\d+)", t)
        it = num(r"Iterations\s+: (\d+)")
        if rc or wrong or not m or not it or "BENCH ok" not in t:
            bad += 1
            print("%s FAILED (exit %d, wrong: %s)" % (e, rc, ", ".join(wrong) or "-")); print("\n".join(t.splitlines()[:12])); continue
        c, i = int(m.group(1)), int(m.group(2))
        f = re.search(r"Compiler flags\s+: (.*)", t); v = re.search(r"Compiler version : (.*)", t)
        print("CoreMark/MHz %.2f   IPC %.2f   %d iterations, %d cycles, %d instructions, CRCs correct" % (it * 1e6 / c, i / c, it, c, i))
        print("   %s, %s" % (v.group(1).strip(), f.group(1).strip()))
        if kanata:
            print("   Kanata trace: " + e[:-4] + ".kanata")
        if re.search(r"^cosim: .*matched", t, re.M): print("   " + re.search(r"^cosim: .*matched", t, re.M).group(0))
sys.exit(1 if bad else 0)
