#!/usr/bin/env python3
"""Compares the events of the counters: rtl/lv_pkg.sv (EV_*), the list for software in sw/include/tessara_pmu.h (PMU_EVENTS) and
the tables in docs/performance-counters.md.

usage: check_events.py [--write] [--json out.json]
  --write   writes the tables of the document from the list for software
  --json    also writes the list for Linux perf (tools/perf/pmu-events/arch/riscv)
"""
import json, os, re, sys
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DOC = R + "/docs/performance-counters.md"
rtl = open(R + "/rtl/lv_pkg.sv").read(); sw = open(R + "/sw/include/tessara_pmu.h").read()
a = {n: int(v) for n, v in re.findall(r"\bEV_([A-Z0-9_]+)\s*=\s*(\d+)\s*[,;]", rtl)}
rows = [(int(n), name, unit, text) for n, name, unit, text in re.findall(r"X\(\s*(\d+),\s*([A-Z0-9_]+),\s*([ncs]),\s*\"([^\"]*)\"\)", sw)]
b = {name: n for n, name, _, _ in rows}
for k in range(1, 6): a["START_%d" % k] = a["START_0"] + k                # a row of numbers in the RTL
bad = ["%s: %s in lv_pkg.sv, %s in tessara_pmu.h" % (n, a.get(n), b.get(n)) for n in sorted(set(a) | set(b)) if a.get(n) != b.get(n)]
size = 1 << int(re.search(r"EVT_S = (\d+);", rtl).group(1))
if len(set(b.values())) != len(b) or max(b.values()) >= size or [r[0] for r in rows] != sorted(b.values()): bad.append("numbers twice, too large or not in order")
if bad: sys.exit("\n".join(bad))

# the document has one table for each range of numbers: <!-- events 1 15 --> ... <!-- end -->
UNIT = {"n": "", "c": "", "s": " (sum)"}
def table(m):
    lo, hi = int(m.group(1)), int(m.group(2)); seen.extend(r[0] for r in rows if lo <= r[0] <= hi)
    return "<!-- events %d %d -->\n| | Name | Counts |\n|--:|---|---|\n" % (lo, hi) + "".join(
        "| %d | `%s` | %s%s |\n" % (n, name, text, UNIT[unit]) for n, name, unit, text in rows if lo <= n <= hi) + "<!-- end -->"
seen = []; doc = open(DOC).read(); new = re.sub(r"<!-- events (\d+) (\d+) -->.*?<!-- end -->", table, doc, flags=re.S)
if seen != [r[0] for r in rows]: sys.exit("docs/performance-counters.md does not have every event once")
if new != doc:
    if "--write" not in sys.argv: sys.exit("the tables in docs/performance-counters.md are old: check_events.py --write")
    open(DOC, "w").write(new)
if "--json" in sys.argv:
    json.dump([{"EventName": "TESSARA_" + name, "EventCode": "0x%x" % n, "BriefDescription": text[0].upper() + text[1:]} for n, name, _, text in rows],
              open(sys.argv[sys.argv.index("--json") + 1], "w"), indent=2)
print("%d events, the numbers agree" % len(b))
