# klayout -b -r gds.py -rd def=... -rd out=...      chip.def + layouts of the cells and of the memories -> GDS
# Cells without a layout are listed at the end.
import pya, os
PDK = '/pdk/'
tech = pya.Technology(); tech.load(PDK + 'klayout.lyt')
opt = tech.load_layout_options
ld = opt.lefdef_config
ld.lef_files = [PDK + 'lef/NangateOpenCellLibrary.tech.lef', PDK + 'lef/NangateOpenCellLibrary.macro.mod.lef', '/sram/lvram.lef']
ld.macro_resolution_mode = 1                    # cells come from the GDS, not from the LEF
ld.read_lef_with_def = False
opt.lefdef_config = ld
ly = pya.Layout(); ly.read(globals()['def'], opt)
top = ly.top_cell()
# layout of the standard cells
lib = pya.Layout(); lib.read(PDK + 'gds/NangateOpenCellLibrary.gds')
if abs(lib.dbu - ly.dbu) > 1e-9: print('database units: library %g, chip %g' % (lib.dbu, ly.dbu))
done, mem, empty = 0, 0, []
for c in list(ly.each_cell()):
    s = lib.cell(c.name)
    if s is not None and c.cell_index() != top.cell_index():
        c.clear(); c.copy_tree(s); done += 1
# layouts of the memories; cells of the same name in two of them get different names here
for c in list(ly.each_cell()):
    f = '/sram/gds/%s.gds.gz' % c.name
    if not os.path.exists(f): continue
    m = pya.Layout(); m.read(f); s = m.cell(c.name)
    q = m.dbu / ly.dbu
    if q < 0.999 or abs(q - round(q)) > 1e-6: print('ERROR: the unit of %s is no multiple of the one of the chip' % c.name); os._exit(1)
    w, l = s.dbbox(), c.dbbox(); c.clear(); c.copy_tree(s); mem += 1        # converts the units
    if abs(w.width() - l.width()) > 0.01 or abs(w.height() - l.height()) > 0.01: print('ERROR: %s: layout %s, outline in the LEF file %s' % (c.name, w, l)); os._exit(1)
for c in ly.each_cell():
    if c.is_empty(): empty.append(c.name)
print('%d library cells and %d memories with layout; without: %s' % (done, mem, ' '.join(sorted(empty)) or 'none'))
ly.write(out)
print('written %s, top cell %s, %.1f x %.1f um' % (out, top.name, top.dbbox().width(), top.dbbox().height()))
