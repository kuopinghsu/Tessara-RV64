#!/usr/bin/env python3
"""Worst path for every pair of modules, from the output of sta.py --groups 400."""
import collections, re, sys
d = collections.OrderedDict()
for l in open(sys.argv[1]):
    m = re.match(r"  ([\d.]+)  (\S+)\s+<- (\S+)\s+(\d+)$", l)
    if not m: continue
    t, e, s, n = float(m.group(1)), m.group(2), m.group(3), int(m.group(4))
    k = (".".join(e.split(".")[:-1]) or "core", ".".join(s.split(".")[:-1]) or "core")
    if k not in d: d[k] = (t, e, s, n)
for k, v in list(d.items())[:int(sys.argv[2]) if len(sys.argv) > 2 else 40]:
    print("%6.2f %3d  %s <- %s" % (v[0], v[3], v[1], v[2]))
