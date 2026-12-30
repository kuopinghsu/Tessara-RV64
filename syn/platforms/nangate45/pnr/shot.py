# klayout -b -r shot.py -rd gds=... -rd png=... [-rd box=x1,y1,x2,y2]      picture of the layout
import pya
v = pya.LayoutView()
v.load_layout(gds, 0)
v.load_layer_props('/pdk/klayout.lyp', True)
v.max_hier()
if 'box' in globals(): v.zoom_box(pya.DBox(*[float(x) for x in box.split(',')]))
else: v.zoom_fit()
for k, c in (('background-color', '#ffffff'), ('grid-visible', 'false'), ('text-visible', 'false')): v.set_config(k, c)
v.save_image_with_options(png, 1600, 1600, 0, 2, 0, pya.DBox(), False)
