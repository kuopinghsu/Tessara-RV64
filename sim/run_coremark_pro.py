#!/usr/bin/env python3
"""Run CoreMark-PRO workloads, check their results, compute the score: run_coremark_pro.py SIMULATOR "OPTIONS" FOLDER WORKLOAD... [-o RESULT.json]

FOLDER has two programs for each workload: NAME.v.elf checks the results of one iteration against the suite's own references, NAME.p.elf is
the run that is measured.  CMP_SPIKE: command that runs the first one, without it the simulator does.  CMP_PART: workloads of which
the second one has only a part; its cycles are scaled by the number of instructions of the whole, counted by the first one.  The score is that of the suite (util/perl/cert_mark.pl): 1000 times the geometric mean of iterations per second,
each divided by that of the reference platform.  Here for one core at 1 MHz, so it is a score per MHz."""
import json, math, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
arg = sys.argv[1:]
result = None
if "-o" in arg: i = arg.index("-o"); result = arg[i + 1]; del arg[i:i + 2]
sim, opts, folder, names = arg[0], arg[1].split(), arg[2], arg[3:]
tag = os.path.basename(os.path.dirname(os.path.abspath(sim)))     # the logs of each simulator have their own names
# iterations per second of the reference platform, from cert_mark.pl
REF = {"cjpeg-rose7-preset": 40.3438, "linear_alg-mid-100x100-sp": 38.5624, "loops-all-mid-10k-sp": 0.87959, "nnet_test": 1.45853, "parser-125k": 4.81116,
       "radix2-big-64k": 99.6587, "sha-test": 48.5201, "zip-test": 21.3618, "core": 0.2855}
MEM = os.environ.get("CMP_MEM", "64")
PART = os.environ.get("CMP_PART", "").split()
SPIKE = os.environ.get("CMP_SPIKE", "").split()

def run(job):
    w, m = job
    e = os.path.join(folder, "%s.%s.elf" % (w, m))
    spike = m == "v" and SPIKE
    r = subprocess.run(SPIKE + [e] if spike else [sim] + opts + ["--mem", MEM, "--stats", e], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    t = r.stdout.decode(errors="replace")
    open("%s.%s.log" % (e[:-4], "spike" if spike else tag), "w").write(t)
    num = lambda p: (lambda x: int(x.group(1)) if x else None)(re.search(p, t))
    c, i, n = num(r"TIMED cycles (\d+)"), num(r"TIMED cycles \d+ instret (\d+)"), num(r"-- \S+:iterations=(\d+)")
    why = []
    if r.returncode or "BENCH ok" not in t: why.append("exit %d" % r.returncode)
    # a part ends with other numbers than the references: then only the comparison with Spike says something
    if re.search(r"ERROR", t) and not (m == "p" and w in PART): why.append("errors reported by the workload")
    if not c or not n: why.append("no time")
    if m == "v" and not re.search(r":fails=0\b", t): why.append("results not verified")
    if not spike and "--cosim" in opts and not re.search(r"^cosim: .*matched", t, re.M): why.append("not compared with Spike")
    return job, c, i, n, why, t

got, whole, bad = {}, {}, 0
jobs = [(w, m) for m in "pv" for w in names]
with ThreadPoolExecutor(int(os.environ.get("JOBS", "4"))) as ex:
    for (w, m), c, i, n, why, t in ex.map(run, jobs):
        if why:
            bad += 1
            print("%s.%s FAILED: %s" % (w, m, ", ".join(why))); print("\n".join(t.splitlines()[-8:])); continue
        if m == "p": got[w] = c, i, n
        else: whole[w] = i, n
for w in PART:
    if w in got and w in whole:
        (c, i, n), (j, k) = got[w], whole[w]
        got[w] = round(c * j / i * n / k), round(j * n / k), n
    else: got.pop(w, None)
print("  %-27s %5s %13s %13s %6s %14s %9s" % ("workload", "iter.", "cycles", "instructions", "IPC", "iter./s at 1GHz", "relative"))
for w in names:
    if w not in got: continue
    c, i, n = got[w]
    print("  %-27s %5d %13d %13d %6.2f %14.3f %9.3f" % (w, n, c, i, i / c, n * 1e9 / c, n * 1e6 / c / REF[w] * 1000))
if set(got) == set(REF) and not bad:
    g = 1000 * math.exp(sum(math.log(n * 1e6 / c / REF[w]) for w, (c, i, n) in got.items()) / len(REF))
    print("  CoreMark-PRO per MHz, one context: %.3f   (relative: the same for each workload)" % g)
    print("  the suite's own check of the results passed for every workload%s%s" % (" (on Spike)" if SPIKE else "", "; measured runs: all instructions as in Spike" if "--cosim" in opts else ""))
    if PART: print("  only a part was measured and then scaled by the number of instructions: " + ", ".join(PART))
    print("  an estimate from short simulated runs, not a certified score; see LICENSE.md of the suite before publishing it")
    if result: json.dump({"score": g, "workloads": {w: list(v) for w, v in got.items()}}, open(result, "w"), indent=1)
else: print("  no score: %d of %d workloads, %d failures" % (len(got), len(REF), bad))
sys.exit(1 if bad else 0)
