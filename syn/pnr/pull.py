#!/usr/bin/env python3
"""usage: pull.py dir [slack limit, ps] [scale of the weights, ps] [delay of wire, ps/um] [rounds] [output file]
Second part of step pull: pull_cells.txt, pull_nets.txt -> pull_moves.txt

The placement keeps wires short on average and does not know which paths are late.  Here every gate with less slack
than the limit moves to the weighted middle of its neighbours; a connection weighs more the later it is, counted with its
new length.  Flip-flops, memories, clock cells and all other gates stay where they are.  Without wires that pull elsewhere,
a chain of late gates ends up on the line between its two ends."""
import sys, math, collections
D = sys.argv[1]; arg = [float(x) for x in sys.argv[2:6]]; LIM, T, C, R = arg + [60, 20, 0.8, 60][len(arg):]; R = int(R)
OUT = sys.argv[6] if len(sys.argv) > 6 else D + '/pull_moves.txt'
X = {}; Y = {}; M = {}
for l in open(D + '/pull_cells.txt'):
    i, m, x, y, b = l.split(); X[i] = float(x); Y[i] = float(y); M[i] = 'BLOCK' if b == '1' else m
slack = {}; arcs = []; port = 0
for l in open(D + '/pull_nets.txt'):
    p = l.replace('{', '').replace('}', '').split()    # Tcl quotes names with brackets
    if len(p) < 2: continue
    if p[0] == '-': continue
    d = p[0]; n = len(p) - 1; w0 = 1.0 / n
    for q in p[1:]:
        if q[0] == '@':
            x, y = q[1:].split(','); port += 1; i = 'P%d' % port; X[i] = float(x); Y[i] = float(y); M[i] = 'BLOCK'; s = 9999
        else: i, s = q.split(':'); s = float(s)
        arcs.append((d, i, s, w0))
        if s < slack.get(d, 9999): slack[d] = s
        if s < slack.get(i, 9999): slack[i] = s
fixed = ('DFF', 'BLOCK', 'LOGIC', 'SDFF', 'DLL', 'DLH', 'TAP', 'FILL')
move = {i for i, s in slack.items() if s < LIM and not M[i].startswith(fixed)}
arcs = [a for a in arcs if a[0] in move or a[1] in move]
nb = collections.defaultdict(list)
for k, (d, i, s, w0) in enumerate(arcs):
    if d in move: nb[d].append((i, k))
    if i in move: nb[i].append((d, k))
x0 = {i: (X[i], Y[i]) for i in move}
def dist(d, i): return (abs(X[d] - X[i]) + abs(Y[d] - Y[i])) / 2000
len0 = [dist(d, i) for d, i, s, w0 in arcs]
def left(k):                                                           # slack of a connection with its new length
    d, i, s, w0 = arcs[k]; l = dist(d, i) - len0[k]
    return s - C * (l if l < 0 else l * (1 + l / 200))                 # new wire has no buffers yet: grows faster
def report(s):
    late = [dist(d, i) for d, i, sl, w0 in arcs if sl < 10]; v = [left(k) for k in range(len(arcs))]
    print('%s: wires with less than 10 ps %.1f mm; estimated worst connection %.0f ps, %d below 0' % (s, sum(late) / 1000, min(v, default=LIM), sum(1 for x in v if x < 0)))
print('%d gates below %.0f ps may move' % (len(move), LIM)); report('before')
order = sorted(move, key=lambda i: (slack[i], i)); w = [0] * len(arcs)
for r in range(R):
    for k, a in enumerate(arcs):
        n = a[3] + math.exp(min(6, max(-6, (T - left(k)) / T)))
        w[k] = n if r == 0 else 0.7 * w[k] + 0.3 * n
    for q in range(3):
        for i in order:
            sw = sx = sy = 0
            for j, k in nb[i]: sw += w[k]; sx += w[k] * X[j]; sy += w[k] * Y[j]
            X[i] += 0.5 * (sx / sw - X[i]); Y[i] += 0.5 * (sy / sw - Y[i])
report('after')
md = {i: (abs(X[i] - x0[i][0]) + abs(Y[i] - x0[i][1])) / 2000 for i in move}
far = [i for i in order if md[i] > 5]
print('%d gates move by more than 5 um, average %.0f, most %.0f um' % (len(far), sum(md[i] for i in far) / max(1, len(far)), max(md.values(), default=0)))
with open(OUT, 'w') as f:
    for i in far: f.write('%s %d %d\n' % (i, X[i], Y[i]))
