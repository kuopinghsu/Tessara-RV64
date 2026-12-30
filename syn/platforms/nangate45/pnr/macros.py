#!/usr/bin/env python3
"""Abstract models (LEF, liberty, Verilog black box, GDS outline) of the SRAM macros of lv_chip.

usage: macros.py platform_dir out_dir      out_dir is syn/memory/openram/lib; netlist.sh calls this only if the files are missing

Nangate45 has no memories.  The platform brings twelve single-port models (fakeram45, made with
CACTI); area and access time of our arrays are fitted to them:  value = a * words^b * bits^c.
A macro with one read and one write port has 8-transistor cells and two decoders: 1.6 x the area.
These are estimates for floorplanning and timing, not layouts: replace them by the macros of a
memory compiler for a real chip.
"""
import glob, math, os, re, sys
SRC, OUT = sys.argv[1], sys.argv[2]
#        name          words bits  mask groups, ports
MACROS = [("ic_tag",     64, 224, 8,  1), ("ic_dat",    64, 128, 1,  1), ("dc_tag",    64, 112, 4, 1), ("dc_dat", 256, 128, 16, 1),
          ("stlb",      128, 280, 4,  1), ("btb",      512,  59, 1,  2), ("bht",     2048,   8, 4, 2), ("tage",   512,  16, 1, 2)]
GRID_X, GRID_Y, PITCH, PW = 0.19, 1.4, 0.28, 0.07          # placement grid, pin pitch (two metal3 tracks), pin width

def fit(rows):
    """least squares of log v = a + b log words + c log bits"""
    M = [[0.0] * 4 for _ in range(3)]
    for w, b, v in rows:
        x = (1.0, math.log(w), math.log(b)); y = math.log(v)
        for i in range(3):
            for j in range(3): M[i][j] += x[i] * x[j]
            M[i][3] += x[i] * y
    for i in range(3):
        p = M[i][i]; M[i] = [q / p for q in M[i]]
        for j in range(3):
            if j != i: M[j] = [q - M[j][i] * r for q, r in zip(M[j], M[i])]
    f = lambda w, b: math.exp(M[0][3] + M[1][3] * math.log(w) + M[2][3] * math.log(b))
    return f, max(abs(f(w, b) / v - 1) for w, b, v in rows)
A, T = [], []
for lef in sorted(glob.glob(SRC + "/lef/fakeram45_*.lef")):
    w, b = map(int, re.search(r"_(\d+)x(\d+)", lef).groups())
    x, y = map(float, re.search(r"SIZE ([\d.]+) BY ([\d.]+)", open(lef).read()).groups())
    q = float(re.search(r'cell_rise\(scalar\) \{\s*values \("([\d.]+)"\)', open(lef.replace("lef", "lib")).read()).group(1))
    A.append((w, b, x * y)); T.append((w, b, q))
assert len(A) == 12
(area, ea), (tacc, et) = fit(A), fit(T)

lib = ["library(lvram) {", " technology (cmos); delay_model : table_lookup; time_unit : \"1ns\"; voltage_unit : \"1V\"; current_unit : \"1uA\";",
       " leakage_power_unit : \"1nW\"; pulling_resistance_unit : \"1kohm\"; capacitive_load_unit (1,ff);",
       " nom_process : 1; nom_temperature : 25; nom_voltage : 1.1;", " default_input_pin_cap : 5; default_output_pin_cap : 0; default_inout_pin_cap : 0; default_max_transition : 0.227;",
       " slew_lower_threshold_pct_rise : 20; slew_upper_threshold_pct_rise : 80; slew_lower_threshold_pct_fall : 20; slew_upper_threshold_pct_fall : 80;",
       " input_threshold_pct_rise : 50; input_threshold_pct_fall : 50; output_threshold_pct_rise : 50; output_threshold_pct_fall : 50;",
       " operating_conditions(tt) { process : 1; temperature : 25; voltage : 1.1; tree_type : balanced_tree; } default_operating_conditions : tt;",
       " lu_table_template(q) { variable_1 : total_output_net_capacitance; index_1 (\"5, 500\"); }"]
lef = ["VERSION 5.7 ;", "BUSBITCHARS \"[]\" ;", "DIVIDERCHAR \"/\" ;"]; vlog = []; total = 0.0
print("%-10s %10s %5s %18s %12s %10s" % ("macro", "words x bits", "ports", "size um", "um2 per bit", "access ns"))
for name, words, bits, groups, ports in MACROS:
    aw = words.bit_length() - 1; m = "lvram_" + name
    ctl = [("clk", 1), ("en", 1), ("we", 1), ("wmask", groups), ("addr", aw)] if ports == 1 else [("clk", 1), ("ren", 1), ("raddr", aw), ("wen", 1), ("waddr", aw), ("wmask", groups)]
    pins = [(n, k, w, "input") for n, w in ctl for k in range(w)]
    for k in range(bits): pins += [("wdata", k, bits, "input"), ("rdata", k, bits, "output")]        # data bits next to each other
    a = area(words, bits) * (1.6 if ports == 2 else 1); t = tacc(words, bits)
    h = max(math.sqrt(a), len(pins) * PITCH + 4); h = math.ceil(h / GRID_Y) * GRID_Y; w = max(math.ceil(a / h / GRID_X) * GRID_X, 10.07); total += w * h
    print("%-10s %6d x %-4d %4s %9.2f x %-7.2f %10.2f %10.3f" % (name, words, bits, "1RW" if ports == 1 else "1R1W", w, h, w * h / words / bits, t))
    # ---- LEF: pins on metal3 at the left edge, supply straps on metal4, everything else blocked up to metal4
    lef += ["MACRO " + m, "  CLASS BLOCK ;", "  FOREIGN %s 0 0 ;" % m, "  ORIGIN 0 0 ;", "  SYMMETRY X Y ;", "  SIZE %.3f BY %.3f ;" % (w, h)]
    y0 = round((h - (len(pins) - 1) * PITCH) / 2 / 0.14) * 0.14 + 0.07; ys = []
    for i, (n, k, wd, d) in enumerate(pins):
        y = y0 + i * PITCH; ys.append(y); pn = n if wd == 1 and n not in ("wmask",) else "%s[%d]" % (n, k)
        lef += ["  PIN " + pn, "    DIRECTION %s ;" % d.upper(), "    USE %s ;" % ("CLOCK" if n == "clk" else "SIGNAL"), "    SHAPE ABUTMENT ;", "    PORT", "      LAYER metal3 ;",
                "      RECT 0.000 %.3f 0.210 %.3f ;" % (y - PW / 2, y + PW / 2), "    END", "  END " + pn]
    for net, off in (("VSS", 1.96), ("VDD", 3.64)):
        lef += ["  PIN " + net, "    DIRECTION INOUT ;", "    USE %s ;" % ("GROUND" if net == "VSS" else "POWER"), "    PORT", "      LAYER metal4 ;"]
        x = off
        while x + 0.28 < w - 1.4: lef.append("      RECT %.3f 2.100 %.3f %.3f ;" % (x, x + 0.28, h - 2.1)); x += 3.36
        lef += ["    END", "  END " + net]
    lef += ["  OBS"] + sum((["    LAYER metal%d ;" % l, "    RECT %.3f 0 %.3f %.3f ;" % (0.28 if l == 3 else 0, w, h)] for l in (1, 2, 3)), []) + ["  END", "END " + m, ""]
    # ---- liberty
    for n, wd in dict.fromkeys((n, wd) for n, _, wd, _ in pins if wd > 1 or n == "wmask"):
        lib.append(" type (%s_%s) { base_type : array; data_type : bit; bit_width : %d; bit_from : %d; bit_to : 0; downto : true; }" % (m, n, wd, wd - 1))
    lib += [" cell(%s) {" % m, "  area : %.3f; dont_touch : true; dont_use : true; interface_timing : true; is_macro_cell : true;" % (w * h),
            "  pg_pin(VDD) { voltage_name : VDD; pg_type : primary_power; } pg_pin(VSS) { voltage_name : VSS; pg_type : primary_ground; }"]
    con = lambda ty, v: "timing() { related_pin : clk; timing_type : %s; rise_constraint(scalar) { values (\"%.3f\"); } fall_constraint(scalar) { values (\"%.3f\"); } }" % (ty, v, v)
    for n, wd, d in dict.fromkeys((n, wd, d) for n, _, wd, d in pins):
        head = "  pin(%s) { " % n if wd == 1 and n != "wmask" else "  bus(%s) { bus_type : %s_%s; " % (n, m, n)
        if n == "clk": lib.append(head + "direction : input; clock : true; capacitance : 25; min_period : %.3f; }" % (t * 2))
        elif d == "input": lib.append(head + "direction : input; capacitance : 5; %s %s }" % (con("setup_rising", 0.05), con("hold_rising", 0.05)))
        else:
            tab = "(q) { values (\"0.009, 0.227\"); }"
            lib.append(head + "direction : output; max_capacitance : 500; timing() { related_pin : clk; timing_type : rising_edge; timing_sense : non_unate; "
                       "cell_rise(scalar) { values (\"%.3f\"); } cell_fall(scalar) { values (\"%.3f\"); } rise_transition%s fall_transition%s } }" % (t, t, tab, tab))
    lib.append(" }")
    vlog += ["(* blackbox *) module %s (" % m, ",\n".join("  %s %s%s" % (d, "[%d:0] " % (wd - 1) if wd > 1 or n == "wmask" else "", n) for n, wd, d in dict.fromkeys((n, wd, d) for n, _, wd, d in pins)), ");", "endmodule", ""]
print("fit of the twelve models: area within %.0f %%, access time within %.0f %%" % (ea * 100, et * 100))
os.makedirs(OUT, exist_ok=True)
open(OUT + "/lvram.lib", "w").write("\n".join(lib + ["}"]) + "\n"); open(OUT + "/lvram.lef", "w").write("\n".join(lef + ["END LIBRARY"]) + "\n"); open(OUT + "/lvram.v", "w").write("\n".join(vlog))
