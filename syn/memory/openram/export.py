#!/usr/bin/env python3
"""usage: export.py [-n] [results] [output]      makes the models of the SRAM macros for synthesis and layout
       export.py -p output [results]         provisional models for synthesis: lvram.lib and lvram.v only
       export.py -c netlist.sp result.json   exit status 0 if the simulation belongs to the netlist
results: syn/build/openram, made by run.sh; output: syn/memory/openram/lib; -n: only tell what is there and what is missing

lvram.lef    outlines, pins and blocked layers, as OpenRAM writes them
lvram.lib    timing, from the circuit simulations of char.py
lvram.v      empty Verilog modules with the ports
gds/*.gz     layouts

Nothing is written before all macros are complete, except with -p: macros that are missing then have the right pins and the
timing of ASSUMED.  The timing file of OpenRAM is not used: its delays come from a formula
that is far too fast (tage: 0.32 ns, simulated 0.58 ns), and it does not say that the data disappear in the next cycle.

Timing model.  Delays and slews of the slowest simulated read, one column per simulated load.  An output has two arcs:
  falling clock edge   the data arrive
  rising clock edge    the old data go away; only the hold check of the register behind the macro sees this one
Setup and hold times, clock widths and period are values the simulation has worked with, not the limits of the macro.
Capacitances of the inputs are assumptions, the same as in syn/platforms/nangate45/pnr/macros.py."""
import glob, gzip, json, math, os, re, shutil, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from char import digest
from macros import MACROS, made, pins
ASSUMED = [dict(T=1.667, H=0.833, load=l, access=0.833 + d, slew=s, stays=0.437) for l, d, s in ((10.0, 0.577, 0.024), (60.0, 0.678, 0.104))]     # lvram_tage
C_IN, C_CLK, SU, HO = 5, 25, 0.10, 0.10                                    # fF, fF, ns, ns: char.py changes the inputs 0.1 ns before and after the edge

def simulated(name, d):
    """correct simulations of the present layout; those at the slowest clock give the delays"""
    sp = digest("%s/%s.sp" % (d, name)); r = []
    for f in sorted(glob.glob("%s/char/%s_*.json" % (d, name))):
        x = json.load(open(f))
        if x["ok"] and x.get("slew") and x["stays"] is not None and x.get("netlist") == sp: r.append(x)
    if not r: return [], []
    k = max((x["T"], x["H"]) for x in r)
    return r, sorted((x for x in r if (x["T"], x["H"]) == k), key=lambda x: x["load"])

def on_grid(text):
    """OpenRAM uses a grid of 2.5 nm, routers of this process 5 nm (MANUFACTURINGGRID).  Pins keep their width, blocked areas grow."""
    g = lambda v, up: "%.3f" % ((math.ceil if up else math.floor)(float(v) / 0.005 + (-1e-4 if up else 1e-4)) * 0.005); o = []; obs = False
    for l in text.split("\n"):
        if re.match(r"\s*OBS\b", l): obs = True
        m = re.match(r"(\s*RECT)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*;", l)
        o.append("%s %s %s %s %s ;" % (m[1], g(m[2], 0), g(m[3], 0), g(m[4], obs), g(m[5], obs)) if m else l)
    return "\n".join(o)

def lef(name, d):
    t = open("%s/%s.lef" % (d, name)).read(); m = re.search(r"(?ms)^MACRO\s+%s\s*$.*?^END\s+%s\s*$" % (name, name), t)
    want = {"vdd", "gnd"} | {p if not n else "%s[%d]" % (p, k) for p, n, _, _ in pins(name) for k in range(n or 1)}
    have = set(re.findall(r"(?m)^\s*PIN\s+(\S+)", m[0]))
    if want != have: sys.exit("%s: pins of the LEF file differ from macros.py: %s" % (name, " ".join(sorted(want ^ have)[:8])))
    w, h = map(float, re.search(r"SIZE\s+([\d.]+)\s+BY\s+([\d.]+)", m[0]).groups())
    return on_grid(m[0]), w, h

down = lambda v: int(v * 100 + 1e-6) / 100                                  # to 10 ps: a clock with equal halves must pass
def cell(name, area, runs, pts):
    o = [" type (%s_%s) { base_type : array; data_type : bit; bit_width : %d; bit_from : %d; bit_to : 0; downto : true; }" % (name, p, n, n - 1) for p, n, _, _ in pins(name) if n]
    loads = ", ".join("%g" % x["load"] for x in pts); tab = lambda v: '(%s_q) { values ("%s"); }' % (name, ", ".join("%.4f" % x for x in v))
    o += [' lu_table_template(%s_q) { variable_1 : total_output_net_capacitance; index_1 ("%s"); }' % (name, loads), " cell(%s) {" % name,
          "  area : %.3f; dont_touch : true; dont_use : true; interface_timing : true; is_macro_cell : true;" % area,
          "  pg_pin(vdd) { voltage_name : VDD; pg_type : primary_power; } pg_pin(gnd) { voltage_name : VSS; pg_type : primary_ground; }"]
    con = lambda c, ty, v: 'timing() { related_pin : %s; timing_type : %s; rise_constraint(scalar) { values ("%.3f"); } fall_constraint(scalar) { values ("%.3f"); } }' % (c, ty, v, v)
    arc = lambda c, ty, dl, sl: "   timing() { related_pin : %s; timing_type : %s; timing_sense : non_unate;\n    cell_rise%s cell_fall%s\n    rise_transition%s fall_transition%s }" % ((c, ty) + (tab(dl),) * 2 + (tab(sl),) * 2)
    for p, n, di, ck in pins(name):
        head = "  bus(%s) { bus_type : %s_%s; " % (p, name, p) if n else "  pin(%s) { " % p
        if ck is None:
            o.append(head + "direction : input; clock : true; capacitance : %g; min_period : %.3f; min_pulse_width_high : %.3f; min_pulse_width_low : %.3f; }"
                     % (C_CLK, min(x["T"] for x in runs), down(min(x["H"] for x in runs)), down(min(x["T"] - x["H"] for x in runs))))
        elif di == "input": o.append(head + "direction : input; capacitance : %g; %s %s }" % (C_IN, con(ck, "setup_rising", SU), con(ck, "hold_rising", HO)))
        else:
            sl = [x["slew"] for x in pts]
            o += [head + "direction : output; max_capacitance : %g;" % pts[-1]["load"], arc(ck, "falling_edge", [x["access"] - x["H"] for x in pts], sl),
                  arc(ck, "rising_edge", [min(x["stays"] for x in runs)] * len(pts), sl), "  }"]
    return o + [" }"]

VHEAD = """// ============================================================================
// Copyright 2026 Kuoping Hsu
// SPDX-License-Identifier: Apache-2.0
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// ============================================================================
// lvram.v : the SRAM macros of rtl/lv_top.sv as black boxes for synthesis: names and pins only
//
// Made by syn/memory/openram/export.py together with the timing (lvram.lib) and the outlines (lvram.lef).
// ============================================================================"""
def verilog(name):
    return "(* blackbox *) module %s (\n%s\n);\nendmodule\n" % (name, ",\n".join("  %s %s%s" % (d, "[%d:0] " % (n - 1) if n else "", p) for p, n, d, _ in pins(name)))

HEAD = ["library(lvram) {", ' technology (cmos); delay_model : table_lookup; time_unit : "1ns"; voltage_unit : "1V"; current_unit : "1uA";',
       ' leakage_power_unit : "1nW"; pulling_resistance_unit : "1kohm"; capacitive_load_unit (1,ff);',
       " nom_process : 1; nom_temperature : 25; nom_voltage : 1.1; voltage_map(VDD, 1.1); voltage_map(VSS, 0);",
       " default_input_pin_cap : 5; default_output_pin_cap : 0; default_inout_pin_cap : 0; default_max_transition : 0.2;",
       " slew_lower_threshold_pct_rise : 30; slew_upper_threshold_pct_rise : 70; slew_lower_threshold_pct_fall : 30; slew_upper_threshold_pct_fall : 70;",
       " input_threshold_pct_rise : 50; input_threshold_pct_fall : 50; output_threshold_pct_rise : 50; output_threshold_pct_fall : 50;",
       " operating_conditions(tt) { process : 1; temperature : 25; voltage : 1.1; tree_type : balanced_tree; } default_operating_conditions : tt;"]

def provisional(out, src):
    B = list(HEAD); V = [VHEAD]; no = []
    for n in MACROS:
        d = "%s/%s" % (src, n); runs, pts = simulated(n, d) if made(n, d) else ([], [])
        if len(pts) < 2: no.append(n); runs = pts = ASSUMED; B.append(" /* %s: assumed timing */" % n)
        B += cell(n, 0, runs, pts); V.append(verilog(n))
    os.makedirs(out, exist_ok=True)
    for f, x in (("lvram.lib", B + ["}"]), ("lvram.v", V)): open("%s/%s" % (out, f), "w").write("\n".join(x) + "\n")
    print("memories: provisional models in %s, assumed timing for %s" % (out, ", ".join(no) or "none")); return 0

def main():
    if sys.argv[1:2] == ["-c"]:                                             # for run.sh: exit status 0 if a simulation belongs to the netlist
        sp, r = sys.argv[2:4]; return not (os.path.isfile(r) and json.load(open(r)).get("netlist") == digest(sp))
    a = sys.argv[1:]; dry = "-n" in a; prov = "-p" in a; a = [x for x in a if x not in ("-n", "-p")]
    if any(x.startswith("-") for x in a) or len(a) > 2 or prov and (dry or not a): sys.exit(__doc__)
    root = os.path.abspath(os.path.join(HERE, "../../.."))
    if prov: return provisional(a[0], a[1] if len(a) > 1 else root + "/syn/build/openram")
    src = a[0] if a else root + "/syn/build/openram"; out = a[1] if len(a) > 1 else root + "/syn/memory/openram/lib"
    miss = 0; L = ["VERSION 5.7 ;", 'BUSBITCHARS "[]" ;', 'DIVIDERCHAR "/" ;']; V = [VHEAD]; B = list(HEAD)
    print("%-13s %18s %12s   %s" % ("macro", "size um", "um2 per bit", "data after the falling clock edge / kept after the rising one, ns"))
    for n in MACROS:
        d = "%s/%s" % (src, n)
        if not made(n, d): print("%-13s no finished layout" % n); miss += 1; continue
        text, w, h = lef(n, d); runs, pts = simulated(n, d); s = "%-13s %8.2f x %-7.2f %12.2f   " % (n, w, h, w * h / MACROS[n][0] / MACROS[n][1])
        if len(pts) < 2: print(s + "needs correct simulations with two loads"); miss += 1; continue
        print(s + "%s / %.3f" % (", ".join("%.3f at %g fF" % (x["access"] - x["H"], x["load"]) for x in pts), min(x["stays"] for x in runs)))
        L += [text, ""]; B += cell(n, w * h, runs, pts); V.append(verilog(n))
    if miss: print("%d of %d macros missing: syn/memory/openram/run.sh makes them.%s" % (miss, len(MACROS), "" if dry else "  Nothing written.")); return 1
    if dry: return 0
    os.makedirs(out + "/gds", exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as t:                         # complete first, then in place
        for f, x in (("lvram.lef", L + ["END LIBRARY"]), ("lvram.lib", B + ["}"]), ("lvram.v", V)): open("%s/%s" % (t, f), "w").write("\n".join(x) + "\n")
        for n in MACROS:
            with open("%s/%s/%s.gds" % (src, n, n), "rb") as i, open("%s/%s.gds.gz" % (t, n), "wb") as o, gzip.GzipFile("", "wb", 9, o, mtime=0) as z: shutil.copyfileobj(i, z)
        for f in os.listdir(t): os.replace("%s/%s" % (t, f), "%s/%s%s" % (out, "gds/" if f.endswith(".gz") else "", f))
    print("written to " + out); return 0
if __name__ == "__main__": sys.exit(main())
