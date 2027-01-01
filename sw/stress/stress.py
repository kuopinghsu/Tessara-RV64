#!/usr/bin/env python3
"""Generate, assemble and run random programs in lockstep with Spike.

usage: stress.py SIM GCC FIRST_SEED COUNT [simulator options...]
GEN chooses the generator: gen (default, everything), gen_io (devices and memory mixed, timer interrupts, wrong paths),
gen_pte (page table entries change while page walks are under way), gen_cbo (cache-block operations and a DMA device),
gen_fwd (loads that need the data of stores shortly before them, of all sizes and in few places), gen_fp (mostly floating point).
The program, ELF and log of every seed are kept in build/stress, build/stress_io, build/stress_pte, build/stress_cbo, build/stress_fwd or build/stress_fp;
other cores than the default add the name of their build directory, so that several can run at the same time.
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
gen = os.environ.get("GEN", "gen")
core = re.sub("^obj", "", os.path.basename(os.path.dirname(os.path.abspath(sim))))   # build/obj_i4/Vtb_top: _i4
work = os.path.normpath(os.path.join(here, "../../build", gen.replace("gen", "stress") + core))
os.makedirs(work, exist_ok=True)
# core cycles per tick of the timer; gen_io and gen_cbo ask for an interrupt every 8 to 100 ticks and would not get on with fewer
TDIV = [30, 100, 100] if gen in ("gen_io", "gen_cbo") else [1, 1, 3, 10]
# The generated programs are assembly. Binutils supports extensions such as Zimop before GCC accepts them in its own -march.
GCC = [gcc, "-march=rv64gc", "-Wa,-march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei_zcb_zimop_zcmop_zawrs_zfa_zfhmin_zicbom_zicboz_sstc_svinval",
       "-mabi=lp64d", "-mcmodel=medany", "-nostdlib", "-static",
       "-Wl,--no-warn-rwx-segments", "-T" + os.path.join(here, "link.ld")]

slow = []       # programs that ran again with a slower timer


def one(seed):
    base = os.path.join(work, str(seed))
    with open(base + ".S", "w") as f:
        subprocess.check_call([sys.executable, os.path.join(here, gen + ".py"), str(seed)], stdout=f)
    subprocess.check_call(GCC + [base + ".S", "-o", base + ".elf"])
    r = random.Random(seed)
    cmd = [sim, "--cosim", "--mem", "64" if gen == "gen_cbo" else "16", "--quiet", "--seed", str(seed), "--tdiv", str(r.choice(TDIV)),
           "--lat", str(r.choice([1, 5, 20, 60, 120])), "--max", "4000000"]
    if r.random() < 0.5:
        cmd.append("--rand")
    if r.random() < 0.3:           # the bus carries out writes with different IDs in any order
        cmd += ["--mix", "--wlat", str(r.choice([4, 30, 100]))]
    cmd += extra + [base + ".elf"]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    if p.returncode == 3:          # only the cycle limit: on a small core the timer can expire again before its handler ends
        k = cmd.index("--tdiv") + 1
        cmd[k] = str(10 * int(cmd[k])); cmd[cmd.index("--max") + 1] = "16000000"; slow.append(seed)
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
      % (len(res) - len(bad), len(res), tot[1], tot[2], tot[3], tot[0])
      + ("; again with a slower timer after 4 million cycles: %s" % " ".join(map(str, sorted(slow))) if slow else ""))
for r in bad[:15]:
    print("  seed %d exit %d after %d instructions: %s" % (r[0], r[1], r[2][1], r[3][:170]))
sys.exit(1 if bad else 0)
