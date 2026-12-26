#!/usr/bin/env python3
"""Run many programs on the simulator in parallel and summarise the results.

usage: run_tests.py SIM RESULT_DIR "SIM OPTIONS" ELF...

Each program writes RESULT_DIR/<suite>-<name>.log (an existing log is
overwritten).  For a simulator in build/obj_X the directory is RESULT_DIR_X, so
that several cores can be tested at the same time.  The exit status is 1 when any program fails.
"""
import concurrent.futures
import os
import re
import subprocess
import sys


def label(path):
    return "-".join(path.split(os.sep)[-3:])


def main():
    sim, out, opts, elfs = sys.argv[1], sys.argv[2], sys.argv[3].split(), sys.argv[4:]
    out += re.sub("^obj", "", os.path.basename(os.path.dirname(os.path.abspath(sim))))
    os.makedirs(out, exist_ok=True)
    limit = os.environ.get("MAXC", "3000000")

    def run(elf):
        log = os.path.join(out, label(elf) + ".log")
        with open(log, "w") as f:
            rc = subprocess.call([sim] + opts + ["--max", limit, elf], stdout=f, stderr=subprocess.STDOUT,
                                 stdin=subprocess.DEVNULL)
        return elf, log, rc

    jobs = int(os.environ.get("JOBS", os.cpu_count() or 4))
    with concurrent.futures.ThreadPoolExecutor(jobs) as ex:
        results = list(ex.map(run, elfs))
    bad = [(e, l, r) for e, l, r in results if r != 0]
    insts = 0
    for _, log, _ in results:
        m = re.search(r"instructions (\d+) IPC", open(log, errors="replace").read())
        insts += int(m.group(1)) if m else 0
    print("passed %d of %d programs (%d instructions)" % (len(results) - len(bad), len(results), insts))
    for elf, log, rc in bad:
        why = [x for x in open(log, errors="replace").read().splitlines()
               if re.search(r"FAIL|MISMATCH|no commit|Assert|rror", x)]
        print("  %-28s exit %d  %s" % (label(elf), rc, (why[0] if why else "")[:140]))
    return 1 if bad else 0


sys.exit(main())
