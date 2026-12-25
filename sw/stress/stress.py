#!/usr/bin/env python3
"""Generate, assemble and run random programs in lockstep with Spike.

usage: stress.py SIM GCC FIRST_SEED COUNT [simulator options...]
The program, ELF and log of every seed are kept in build/stress.
"""
import concurrent.futures
import os
import random
import re
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
sim, gcc, first, count = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
extra = sys.argv[5:]
work = os.path.normpath(os.path.join(here, "../../build/stress"))
os.makedirs(work, exist_ok=True)
GCC = [gcc, "-march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei", "-mabi=lp64d", "-mcmodel=medany", "-nostdlib", "-static",
       "-Wl,--no-warn-rwx-segments", "-T" + os.path.join(here, "link.ld")]


def one(seed):
    base = os.path.join(work, str(seed))
    with open(base + ".S", "w") as f:
        subprocess.check_call([sys.executable, os.path.join(here, "gen.py"), str(seed)], stdout=f)
    subprocess.check_call(GCC + [base + ".S", "-o", base + ".elf"])
    r = random.Random(seed)
    cmd = [sim, "--cosim", "--mem", "16", "--quiet", "--seed", str(seed), "--tdiv", str(r.choice([1, 1, 3, 10])),
           "--lat", str(r.choice([1, 5, 20, 60, 120])), "--max", "16000000"]
    if r.random() < 0.5:
        cmd.append("--rand")
    cmd += extra + [base + ".elf"]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    txt = p.stdout.decode(errors="replace")
    with open(base + ".log", "w") as f:
        f.write(" ".join(cmd) + "\n" + txt)
    m = re.search(r"cycles (\d+) instructions (\d+)", txt)
    t = re.search(r"matched, (\d+) traps \((\d+)", txt)
    why = [s for s in txt.splitlines() if re.search(r"MISMATCH|FAIL|no commit|Assert|rror", s)]
    n = [int(v) for v in (m.groups() if m else (0, 0))] + [int(v) for v in (t.groups() if t else (0, 0))]
    return seed, p.returncode, n, why[0] if why else ""


with concurrent.futures.ThreadPoolExecutor(int(os.environ.get("JOBS", os.cpu_count() or 4))) as ex:
    res = list(ex.map(one, range(first, first + count)))
bad = [r for r in res if r[1]]
tot = [sum(r[2][i] for r in res) for i in range(4)]
print("%d of %d random programs matched: %d instructions, %d traps, %d interrupts, %d cycles"
      % (len(res) - len(bad), len(res), tot[1], tot[2], tot[3], tot[0]))
for r in bad[:15]:
    print("  seed %d exit %d after %d instructions: %s" % (r[0], r[1], r[2][1], r[3][:170]))
sys.exit(1 if bad else 0)
