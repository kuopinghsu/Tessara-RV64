#!/usr/bin/env python3
"""The SRAM macros of lv_top and their OpenRAM configurations.
usage: macros.py names                 macro names, one per line
       macros.py config name outdir    prints the configuration for sram_compiler.py
       macros.py made name dir         exit status 0 if dir has the finished layout of this configuration

name: words, bits, bits per write mask (0: none), ports, words per row.  The shapes are those of the comment in
rtl/lv_pkg.sv.  Words per row keep the bit lines short (64 or 128 rows)."""
import os, sys
MACROS = {
    "lvram_ic_tag": (64, 224, 28, "1rw", 1),       # 8 ways
    "lvram_dc_tag": (64, 80, 20, "1rw", 1),        # 4 ways, without the 8 bits kept in flip-flops
    "lvram_dc_dat": (256, 128, 8, "1rw", 2),       # one way of the D-cache or of the I-cache
    "lvram_stlb": (128, 280, 70, "1rw", 1),        # 4 ways
    "lvram_btb": (512, 59, 0, "1r1w", 4),
    "lvram_bht": (2048, 8, 2, "1r1w", 16),     # 8 words per row: 256 rows, too slow for the sense amplifiers
    "lvram_tage": (512, 16, 0, "1r1w", 8),
}
def config(name, out):
    words, bits, ws, ports, wpr = MACROS[name]
    c = ["word_size = %d" % bits, "num_words = %d" % words, "words_per_row = %d" % wpr, "num_banks = 1"]
    if ws: c.append("write_size = %d" % ws)
    c += ["num_rw_ports = %d" % (ports == "1rw"), "num_r_ports = %d" % (ports == "1r1w"), "num_w_ports = %d" % (ports == "1r1w")]
    c.append("# with the write enable of circuit.py")                       # made(): layouts without it do not count
    c += ['tech_name = "freepdk45"', "nominal_corner_only = False", 'process_corners = ["TT"]', "supply_voltages = [1.1]", "temperatures = [25]",
          "route_supplies = True", "perimeter_pins = True", "check_lvsdrc = False", "use_conda = False", "num_threads = 1",
          'output_name = "%s"' % name, 'output_path = "%s"' % out]
    return "\n".join(c) + "\n"
def pins(name):
    """(pin, bits or 0 for a single pin, direction, clock) in the order of the Verilog file of OpenRAM"""
    words, bits, ws, ports, _ = MACROS[name]; aw = (words - 1).bit_length(); rw = ports == "1rw"
    p = [("clk0", 0, "input", None), ("csb0", 0, "input", "clk0")] + ([("web0", 0, "input", "clk0")] if rw else [])
    if ws: p.append(("wmask0", bits // ws, "input", "clk0"))
    p += [("addr0", aw, "input", "clk0"), ("din0", bits, "input", "clk0")]
    if rw: return p + [("dout0", bits, "output", "clk0")]
    return p + [("clk1", 0, "input", None), ("csb1", 0, "input", "clk1"), ("addr1", aw, "input", "clk1"), ("dout1", bits, "output", "clk1")]
def made(name, d):
    """The Verilog file is the last one OpenRAM writes.  The corner does not change the layout, and the timing of OpenRAM is not used."""
    keep = lambda t: [l for l in t.splitlines() if not l.startswith(("nominal_corner", "process_corner", "supply_volt", "temperat", "output_path"))]
    f = lambda e: "%s/%s.%s" % (d, name, e)
    if not all(os.path.isfile(f(e)) and os.path.getsize(f(e)) for e in ("gds", "lef", "sp", "v")): return False
    c = "%s/cfg_%s.py" % (d, name)
    return os.path.isfile(c) and keep(open(c).read()) == keep(config(name, d))
if __name__ == "__main__":
    if sys.argv[1:] == ["names"]: print("\n".join(MACROS))
    elif sys.argv[1:2] == ["config"]: print(config(sys.argv[2], sys.argv[3]), end="")
    elif sys.argv[1:2] == ["made"]: sys.exit(not made(sys.argv[2], sys.argv[3]))
    else: sys.exit(__doc__)
