# klayout -b -r antenna.py      which nets have the antenna violations, and what drives them
# The deck accepts every net with a diode, and the drain of the driving gate is one.  So only nets without a driver in
# the layout can be reported: outputs of the memories (outlines without transistors) and input pins of the chip.
import pya, re, collections
PDK, O = '/pdk/', '/o/'
tech = pya.Technology(); tech.load(PDK + 'klayout.lyt'); opt = tech.load_layout_options
ld = opt.lefdef_config; ld.read_lef_with_def = False; ld.net_property_name = 1
ld.lef_files = [PDK + 'lef/NangateOpenCellLibrary.tech.lef', PDK + 'lef/NangateOpenCellLibrary.macro.mod.lef', '/sram/lvram.lef']
opt.lefdef_config = ld
ly = pya.Layout(); ly.read(O + 'chip.def', opt); top = ly.top_cell()
db = pya.ReportDatabase('a'); db.load(O + 'drc/antenna.lyrdb')
nets = collections.Counter()
for it in db.each_item():
    metal = int(re.match(r'METAL(\d+)', db.category_by_id(it.category_id()).name()).group(1))
    lay = ly.layer(9 + 2 * metal, 0)
    for v in it.each_value():
        if not v.is_polygon(): continue
        box = v.polygon().bbox(); names = set()
        for s in top.begin_shapes_rec_touching(lay, box.enlarged(-0.001, -0.001)):
            n = s.shape().property(1)
            if n: names.add(str(n))
        nets[names.pop() if len(names) == 1 else '?' + ' '.join(sorted(names))] += 1
# drivers: macro outputs, chip inputs, or a cell
want = set(nets); drv = {}; cur = None; kind = {}; sect = None
for l in open(O + 'chip.def'):
    m = re.match(r'(COMPONENTS|PINS|NETS|SPECIALNETS) ', l)
    if m: sect = m.group(1)
    if sect == 'COMPONENTS':
        m = re.match(r'\s*- (\S+) (\S+)', l)
        if m and m.group(2).startswith('lvram_'): kind[m.group(1)] = m.group(2)
    if sect == 'NETS':
        m = re.match(r'\s*- (\S+)', l)
        if m: cur = m.group(1).replace('\\', '')
        if cur in want or cur is None or cur.replace('\\', '') in want:
            for a, b in re.findall(r'\( (\S+) (\S+) \)', l):
                if a == 'PIN': drv.setdefault(cur, 'chip input ' + re.sub(r'\[.*', '', b))
                elif a in kind and b.startswith('rdata'): drv[cur] = 'memory ' + kind[a]
c = collections.Counter(drv.get(n.replace('\\', ''), 'other: ' + n) for n in nets for _ in range(nets[n]))
print('%d violations on %d nets' % (sum(nets.values()), len(nets)))
for k, v in c.most_common(12): print('%7d  driven by %s' % (v, k))
