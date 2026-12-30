# usage: drc_deck.py deck.lydrc out_dir threads
# Splits the DRC deck of the PDK into three that can run side by side: feol, beol (with the grid check), antenna.
# The rules stay as they are; only the way KLayout works on the data changes: the whole deck in hierarchical mode does
# not end, because the wells form one polygon over the chip.  feol and beol run on the windows of drc_split.py, a small
# layout each: the metals hierarchical (flat, the supply rails of a memory take minutes), the devices flat.  Antennas need
# the connections of the whole chip, which only the hierarchical mode has.
import re, sys
deck, out, threads = sys.argv[1:4]
src = open(deck).read()
def sub(pat, new, s):
    s, n = re.subn(pat, lambda m: new, s, flags=re.M)
    assert n == 1, (pat, n)
    return s
gate = re.search(r'^\s*(gate = .*)$', src, re.M).group(1)
for name, groups in ('feol', ['FEOL']), ('beol', ['BEOL', 'OFFGRID']), ('antenna', ['ANTENNA']):
    s = src
    for g in 'FEOL', 'BEOL', 'OFFGRID', 'ANTENNA': s = sub(r'^%s\s*= true' % g, '%s = %s' % (g, 'true' if g in groups else 'false'), s)
    s = sub(r'^threads\(.*\)$', 'threads(%s)' % threads, s)
    if name == 'antenna': s = sub(r'^connect\(gate, poly\)$', gate + '\nconnect(gate, poly)', s)       # defined in the FEOL part only
    else:
        for l in ['^deep$'] * (name == 'feol') + [r'^tiles\(.*\)$', r'^tile_borders\(.*\)$']: s = sub(l, '# one window', s)
    open('%s/%s.lydrc' % (out, name), 'w').write(s)
