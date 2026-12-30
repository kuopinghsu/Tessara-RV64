"""Adapt ORFS FakeRAM timing to the lv_top SRAM pinout for synthesis STA."""
from pathlib import Path
import sys

SYN = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(SYN / "common/scripts"), str(SYN / "memory/openram")]
from liberty import nums, parse, tokens
from macros import MACROS, pins

# Use same-depth proxies. The 128x64 model supplies the separate-port reference.
# For 1R1W, take the slower of the same-depth SRAM and the 1R1W reference.
PROXIES = {
    "lvram_ic_tag": "fakeram7_64x256",
    "lvram_dc_tag": "fakeram7_64x256",
    "lvram_dc_dat": "fakeram_256x128",
    "lvram_stlb": "fakeram7_128x64",
    "lvram_btb": "fakeram_512x128",
    "lvram_bht": "fakeram7_2048x39",
    "lvram_tage": "fakeram_512x128",
}
HEAD = """library(lvram_fakeram) {
  technology(cmos);
  delay_model : table_lookup;
  time_unit : "1ns";
  capacitive_load_unit(1,pf);
  nom_voltage : 0.7;
  nom_temperature : 25;
  slew_lower_threshold_pct_rise : 20;
  slew_upper_threshold_pct_rise : 80;
  slew_lower_threshold_pct_fall : 20;
  slew_upper_threshold_pct_fall : 80;
  input_threshold_pct_rise : 50;
  input_threshold_pct_fall : 50;
  output_threshold_pct_rise : 50;
  output_threshold_pct_fall : 50;
  lu_table_template(delay) {
    variable_1 : input_net_transition;
    variable_2 : total_output_net_capacitance;
    index_1("0.009, 0.227");
    index_2("0.005, 0.500");
  }
  lu_table_template(load) {
    variable_1 : total_output_net_capacitance;
    index_1("0.005, 0.500");
  }
"""


def characterize(path):
    lib = next(group for group in parse(tokens(path)).sub if group.k == "library")
    if lib.at["time_unit"] != "1ns" or lib.at["capacitive_load_unit"] != ["1", "pf"]:
        raise ValueError(f"unexpected timing units in {path}")
    cell = next(group for group in lib.sub if group.k == "cell")
    caps = {True: [], False: []}
    values = {kind: [] for kind in (
        "min_period", "setup_rising", "hold_rising", "cell_rise", "cell_fall",
        "rise_transition", "fall_transition")}
    for port in (group for group in cell.sub if group.k in ("pin", "bus")):
        if port.at["direction"] == "input":
            clock = port.at.get("clock") == "true"
            caps[clock].append(float(port.at["capacitance"]))
            if clock:
                values["min_period"].append(float(port.at["min_period"]))
        for arc in (group for group in port.sub if group.k == "timing"):
            kind = arc.at["timing_type"]
            for table in arc.sub:
                if kind in ("setup_rising", "hold_rising"):
                    values[kind].extend(nums(table.at["values"]))
                elif table.k in ("cell_rise", "cell_fall"):
                    values[table.k].extend(nums(table.at["values"]))
                elif table.k in ("rise_transition", "fall_transition"):
                    if nums(table.at["index_1"]) != [0.005, 0.5]:
                        raise ValueError(f"unexpected output slew load points in {path}")
                    values[table.k].append(nums(table.at["values"]))
    result = {kind: max(samples) for kind, samples in values.items() if not kind.endswith("transition")}
    for kind in ("rise_transition", "fall_transition"):
        result[kind] = [max(point) for point in zip(*values[kind])]
    result.update(clock_cap=max(caps[True]), input_cap=max(caps[False]))
    return result


def emit(platform, out):
    source = platform / "lib/NLDM"
    profiles = {model: characterize(source / f"{model}.lib")
                for model in sorted(set(PROXIES.values()) | {"fakeregfile_128x64"})}
    liberty, verilog = [HEAD], []
    for name, model in PROXIES.items():
        pinout = pins(name)
        dual = MACROS[name][3] == "1r1w"
        profile = profiles[model].copy()
        if dual:
            reference = profiles["fakeregfile_128x64"]
            for key, value in profile.items():
                profile[key] = ([max(a, b) for a, b in zip(value, reference[key])]
                                if isinstance(value, list) else max(value, reference[key]))
        print(f"{name}: {model}" + (" and fakeregfile_128x64" if dual else ""))
        ports = []
        for pin, width, direction, _ in pinout:
            ports.append(f"  {direction} " + (f"[{width - 1}:0] " if width else "") + pin)
            if width:
                liberty.append(f"  type({name}_{pin}) {{ base_type : array; data_type : bit;"
                               f" bit_width : {width}; bit_from : {width - 1}; bit_to : 0; downto : true; }}")
        verilog.append(f"(* blackbox *) module {name}(\n" + ",\n".join(ports) + "\n);\nendmodule")
        depth, bits, _, _, _ = MACROS[name]
        liberty.append(f"  cell({name}) {{ interface_timing : true;"
                       f" memory() {{ type : ram; address_width : {(depth - 1).bit_length()}; word_width : {bits}; }}")
        for pin, width, direction, clock in pinout:
            kind = "bus" if width else "pin"
            liberty.append(f"    {kind}({pin}) {{")
            if width:
                liberty.append(f"      bus_type : {name}_{pin};")
            liberty.append(f"      direction : {direction};")
            if clock is None:
                liberty.append(f"      clock : true; capacitance : {profile['clock_cap']};"
                               f" min_period : {profile['min_period']};")
            elif direction == "input":
                liberty.append(f"      capacitance : {profile['input_cap']};")
                for check in ("setup_rising", "hold_rising"):
                    value = profile[check]
                    liberty.append(f'      timing() {{ related_pin : "{clock}"; timing_type : {check};'
                                   f' rise_constraint(scalar) {{ values("{value}"); }}'
                                   f' fall_constraint(scalar) {{ values("{value}"); }} }}')
            else:
                address = "addr1" if dual else "addr0"
                liberty.append("      max_capacitance : 0.500;")
                liberty.append(f"      memory_read() {{ address : {address}; }}")
                liberty.append(f'      timing() {{ related_pin : "{clock}";'
                               ' timing_type : rising_edge; timing_sense : non_unate;')
                for edge in ("rise", "fall"):
                    low, high = profile[f"{edge}_transition"]
                    value = profile[f"cell_{edge}"]
                    liberty.append(f'        cell_{edge}(delay) {{ index_1("0.009, 0.227"); index_2("0.005, 0.500");'
                                   f' values("{value}, {value}", "{value}, {value}"); }}'
                                   f' {edge}_transition(load) {{ index_1("0.005, 0.500"); values("{low}, {high}"); }}')
                liberty.append("      }")
            liberty.append("    }")
        liberty.append("  }")
    (out / "lvram.lib").write_text("\n".join(liberty + ["}", ""]))
    (out / "lvram.v").write_text("\n".join(verilog) + "\n")
    (out / "sram_min_period_ps.txt").write_text(f"{max(p['min_period'] for p in profiles.values()) * 1000:g}\n")


if __name__ == "__main__":
    emit(*map(Path, sys.argv[1:]))
