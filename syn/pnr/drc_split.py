# klayout -b -r drc_split.py -rd n=columns,rows [-rd extra=layer,l,b,r,t]      chip.gds -> drc/win/<i>_<j>.gds, drc/win/windows.txt
# Cuts the chip into windows with a border around each.  Shapes cut off at the outer edge of the border cause violations of their own
# there; drc_count.py counts only what touches the window itself.  The border is wider than twice the longest distance of a rule.
# extra: one more rectangle (GDS layer, um), to see that the check finds an error
import pya, os, glob
O = '/o/drc/win/'; BORDER = 8.0
os.makedirs(O, exist_ok=True)
for f in glob.glob(O + '*'): os.remove(f)
nx, ny = [int(x) for x in globals().get('n', '5,10').split(',')]
ly = pya.Layout(); ly.read('/o/chip.gds'); top = ly.top_cell(); bb = top.dbbox()
if 'extra' in globals():
    v = [float(x) for x in extra.split(',')]; top.shapes(ly.layer(int(v[0]), 0)).insert(pya.DBox(*v[1:]))
grid = lambda x: round(x / 0.005) * 0.005
xs = [grid(bb.left + bb.width() * i / nx) for i in range(nx + 1)]; ys = [grid(bb.bottom + bb.height() * j / ny) for j in range(ny + 1)]
with open(O + 'windows.txt', 'w') as w:
    for i in range(nx):
        for j in range(ny):
            b = pya.DBox(xs[i], ys[j], xs[i + 1], ys[j + 1]); t = pya.Layout(); t.dbu = ly.dbu; k = '%d_%d' % (i, j)
            for l in ly.layer_indexes(): t.insert_layer_at(l, ly.get_info(l))        # clip_into does not make them
            c = ly.clip_into(top.cell_index(), t, b.enlarged(BORDER, BORDER).to_itype(ly.dbu)); t.cell(c).name = 'WINDOW'
            full = [n for n in (1, 10, 11) if not t.cell(c).begin_shapes_rec(t.layer(n, 0)).at_end()]
            if len(full) < 3: print('ERROR: window %s: active, contacts or metal1 are missing' % k); os._exit(1)
            t.write(O + k + '.gds'); w.write('%s %.3f %.3f %.3f %.3f\n' % (k, b.left, b.bottom, b.right, b.top))
