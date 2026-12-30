#!/usr/bin/env python3
"""Compact view of the paths in a sta.py report whose end point matches a pattern."""
import re, sys
t = open(sys.argv[1]).read().split("\npath to ")[1:]
for p in t:
    h, *ls = p.split("\n")
    if not re.search(sys.argv[2], h): continue
    print("== " + h); run = 0; out = []
    for l in ls:
        m = re.match(r"\s+([\d.]+) (\S+) (\S+)\s+fo (\d+)\s*(.*)", l)
        if not m: continue
        n = re.sub(r"\$flatten\\?|\$abc\$\d+\$|\\", "", m.group(5)); buf = m.group(3).startswith(("BUF", "CLKBUF"))
        if buf: run += 1; continue
        if run: out.append("      [%d buffers]" % run); run = 0
        out.append("%s %s %-10s fo%-3s %s" % (m.group(1), m.group(2), m.group(3)[:10], m.group(4), "" if "new_n" in n else n[:70]))
    # drop anonymous gates between named nets, but count them
    k = 0
    for o in out:
        if o.rstrip().endswith(tuple("0123456789")) and len(o.split()) <= 4 and "buffers" not in o: k += 1; continue
        print(("  +%d gates " % k if k else "           ") + o); k = 0
    if k: print("  +%d gates" % k)
