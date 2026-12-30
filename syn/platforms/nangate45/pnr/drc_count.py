# usage: drc_count.py [windows.txt] report.lyrdb ...      number of violations of every rule in KLayout reports
# With windows.txt of drc_split.py, reports named <window>.<deck>.lyrdb: only violations that touch their window count, once each.
import re, sys, os, collections
arg = sys.argv[1:]; win = {}
if arg[0].endswith('.txt'): win = {l.split()[0]: [float(x) for x in l.split()[1:]] for l in open(arg.pop(0))}
n, text, where, seen, cut = collections.Counter(), {}, collections.defaultdict(list), set(), 0
for f in arg:
    s = open(f, errors='replace').read(); w = win.get(os.path.basename(f).split('.')[0])
    if '</report-database>' not in s: sys.exit('ERROR: %s is not complete' % f)
    for m in re.finditer(r'<name>(.*?)</name>\s*<description>(.*?)</description>', s): text[m.group(1).strip("'")] = m.group(2)
    for m in re.finditer(r'(?s)<item>(.*?)</item>', s):
        cat = re.search(r'<category>(.*?)</category>', m.group(1)).group(1).strip("'")
        v = re.findall(r'<value>(.*?)</value>', m.group(1)); xy = [float(x) for x in re.findall(r'-?\d+(?:\.\d+)?', ' '.join(v))]
        x, y = xy[0::2] or [0], xy[1::2] or [0]
        if w and (max(x) < w[0] or min(x) > w[2] or max(y) < w[1] or min(y) > w[3]): cut += 1; continue
        if win and (cat, *v) in seen: continue
        seen.add((cat, *v)); n[cat] += 1; where[cat].append((min(x), min(y)))
rules = [k for k in text if k in n or re.match(r'[A-Z]+[0-9]*[._]', k)]
if win:
    got = collections.Counter(os.path.basename(f).split('.')[0] for f in arg); miss = [k for k in win if not got[k]]
    if miss: sys.exit('ERROR: no report for the windows ' + ' '.join(miss))
print('%d rules checked%s, %d violations' % (len(rules), ' in %d windows' % len(win) if win else '', sum(n.values())))
for k, v in n.most_common(): print('%8d  %-16s %s   at %s' % (v, k, text.get(k, ''), ', '.join('(%.2f, %.2f)' % p for p in where[k][:3])))
