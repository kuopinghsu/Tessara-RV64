"""Combine the five ASAP7 NLDM families at a selected PVT and threshold voltage."""
import argparse
import gzip
from pathlib import Path
import re

FAMILIES = ("SEQ", "AO", "INVBUF", "OA", "SIMPLE")
GROUP = re.compile(r"^[ \t]*(\w+)\s*\(\s*([^)]*?)\s*\)\s*\{", re.M)


def read(path):
    if path.suffix == ".gz":
        with gzip.open(path, "rt") as source:
            return source.read()
    return path.read_text()


def merge(platform, out, corner="TT", vt="RVT"):
    headers, cells = [], []
    for family in FAMILIES:
        matches = list((platform / "lib/NLDM").glob(f"asap7sc7p5t_{family}_{vt}_{corner}_nldm_*.lib*"))
        if len(matches) != 1:
            raise ValueError(f"expected one {vt} {corner} NLDM {family} library in {platform}/lib/NLDM")
        source = read(matches[0])
        first_cell = re.search(r"^\s*cell\s*\(", source, re.M)
        if not first_cell:
            raise ValueError(f"no cells in {matches[0]}")
        headers.append(source[:first_cell.start()])
        cells.append(source[first_cell.start():source.rfind("}")])
    # ASAP7 uses common template names. Cell tables contain their own indices.
    known = {match.group(2) for match in GROUP.finditer(headers[0])}
    extra = []
    for header in headers[1:]:
        for match in GROUP.finditer(header):
            kind, name = match.groups()
            if not kind.endswith("_template") or name in known:
                continue
            end = header.index("}", match.end()) + 1
            extra.append(header[match.start():end])
            known.add(name)
    (out / "cells.lib").write_text(headers[0] + "\n".join(extra + cells) + "\n}\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--corner", choices=("TT", "SS"), default="TT")
    parser.add_argument("--vt", choices=("RVT", "LVT", "SLVT"), default="RVT")
    args = parser.parse_args()
    merge(args.platform, args.out, args.corner, args.vt)
