#!/usr/bin/env python3
"""Assemble the core SRAM interfaces from routable ORFS ASAP7 FakeRAM abstracts."""

import argparse
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "openram"))
from macros import MACROS, pins

TAG_RAM = {"lvram_ic_tag": "fakeram7_64x28", "lvram_dc_tag": "fakeram_64x20"}
REGISTER_FILE = "fakeregfile_128x64"
PRIMITIVES = {
    "fakeram7_64x28": {"rd_out": 28, "addr_in": 6, "we_in": 0, "wd_in": 28, "clk": 0, "ce_in": 0},
    "fakeram_64x20": {"rd_out": 20, "addr_in": 6, "we_in": 0, "wd_in": 20, "clk": 0, "ce_in": 0},
    REGISTER_FILE: {
        "rdata_out": 64, "raddr_in": 7, "ren_in": 0, "rclk": 0,
        "wdata_in": 64, "waddr_in": 7, "wmask_in": 64, "wen_in": 0, "wclk": 0,
    },
}


def port(direction, name, width):
    return f"  {direction} " + (f"[{width - 1}:0] " if width else "") + name


def module(name, ports, body=(), *, blackbox=False):
    annotation = "(* blackbox *) " if blackbox else ""
    return "\n".join([f"{annotation}module {name}(", ",\n".join(ports), ");", *body, "endmodule", ""])


def instance(cell, name, **pins):
    return f"  {cell} {name} (" + ", ".join(f".{pin}({signal})" for pin, signal in pins.items()) + ");"


def tag_ram(name, width, granularity):
    return [
        instance(TAG_RAM[name], f"way{i}", clk="clk0", addr_in="addr0",
                 ce_in=f"!csb0 && (web0 || wmask0[{i}])", we_in="!web0",
                 wd_in=f"din0[{i * granularity} +: {granularity}]",
                 rd_out=f"dout0[{i * granularity} +: {granularity}]")
        for i in range(width // granularity)
    ]


def masked_ram(depth, width, granularity, dual_port):
    banks = depth // 128
    read_address = "addr1" if dual_port else "addr0"
    read_clock = "clk1" if dual_port else "clk0"
    read_enable = "!csb1" if dual_port else "(!csb0 && web0)"
    write_enable = "!csb0" if dual_port else "(!csb0 && !web0)"
    result = "dout1" if dual_port else "dout0"
    body = []
    if banks > 1:
        bits = (banks - 1).bit_length()
        body += [
            f"  wire [{width - 1}:0] read_words [0:{banks - 1}];",
            f"  reg [{bits - 1}:0] read_bank;",
            f"  always @(posedge {read_clock}) if ({read_enable}) read_bank <= {read_address}[{bits + 6}:7];",
            f"  assign {result} = read_words[read_bank];",
        ]
    for bank in range(banks):
        rd, wr = read_enable, write_enable
        if banks > 1:
            rd += f" && ({read_address}[{bits + 6}:7] == {bits}'d{bank})"
            wr += f" && (addr0[{bits + 6}:7] == {bits}'d{bank})"
        for lo in range(0, width, 64):
            count = min(width - lo, 64)
            name = f"bank{bank}_bit{lo}"
            bitslice = f"din0[{lo} +: {count}]"
            masks = [f"wmask0[{i // granularity}]" if granularity else "1'b1"
                     for i in range(lo + count - 1, lo - 1, -1)]
            if count < 64:
                bitslice = "{" + f"{64 - count}'b0, {bitslice}" + "}"
                masks.insert(0, f"{64 - count}'b0")
            output = f"read_words[{bank}]" if banks > 1 else result
            body += [
                f"  wire [63:0] q_{name};",
                instance(REGISTER_FILE, name, rclk=read_clock, raddr_in=f"{read_address}[6:0]", ren_in=rd,
                         rdata_out=f"q_{name}", wclk="clk0", waddr_in="addr0[6:0]", wen_in=wr,
                         wdata_in=bitslice, wmask_in="{" + ", ".join(masks) + "}"),
                f"  assign {output}[{lo} +: {count}] = q_{name}[{count - 1}:0];",
            ]
    return body


def generate_verilog():
    declarations = []
    for cell, ports in PRIMITIVES.items():
        declarations.append(module(cell, [port("output" if name in ("rd_out", "rdata_out") else "input",
                                               name, width) for name, width in ports.items()], blackbox=True))
    wrappers = []
    for name, (depth, width, granularity, kind, _) in MACROS.items():
        body = (tag_ram(name, width, granularity) if name in TAG_RAM
                else masked_ram(depth, width, granularity, kind == "1r1w"))
        wrappers.append(module(name, [port(direction, pin, bits) for pin, bits, direction, _ in pins(name)], body))
    return "\n".join(declarations), "\n".join(wrappers)


def merge_liberty(platform):
    headers, bodies, extras = [], [], []
    for cell, ports in PRIMITIVES.items():
        lef = (platform / "lef" / f"{cell}.lef").read_text()
        physical = set(re.findall(r"^\s*PIN\s+(\S+)", lef, re.M))
        expected = {pin for name, width in ports.items()
                    for pin in ([f"{name}[{i}]" for i in range(width)] if width else [name])}
        if not expected <= physical or not {"VDD", "VSS"} <= physical:
            raise ValueError(f"{cell}: missing physical pins: {sorted((expected | {'VDD', 'VSS'}) - physical)}")

        liberty = (platform / "lib/NLDM" / f"{cell}.lib").read_text()
        first_cell = re.search(r"^\s*cell\s*\(\s*" + re.escape(cell) + r"\s*\)", liberty, re.M)
        if not first_cell or not re.search(r'^\s*time_unit\s*:\s*"1ns"', liberty, re.M):
            raise ValueError(f"{cell}: incompatible nominal Liberty view")
        head = liberty[:first_cell.start()]
        headers.append(head)
        if len(headers) > 1:
            # FakeRAM lookup templates and bus types are flat groups, named per macro.
            extras.extend(re.findall(r"^\s*(?:type|\w+_template)\s*\([^)]*\)\s*\{[^{}]*\}", head, re.M))
        bodies.append(liberty[first_cell.start():liberty.rfind("}")])
    header = re.sub(r"(library\s*\()[^)]+", r"\g<1>asap7_physical_fakeram", headers[0], count=1)
    return "\n".join([header, *extras, *bodies, "}", ""])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    liberty = merge_liberty(args.platform)
    declarations, wrappers = generate_verilog()
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "lvram_TC.lib").write_text(liberty, newline="\n")
    (args.output / "memory.v").write_text(declarations + wrappers, newline="\n")
