#!/usr/bin/env python3
"""Route the six core variants in sequence and publish their corner data."""

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[3]
BUILD = ROOT / "syn/build/routed-matrix"
REPORT = ROOT / "docs/layout.md"
START = "<!-- routed-ppa:start -->"
END = "<!-- routed-ppa:end -->"


@dataclass
class Result:
    platform: str
    issue: int
    target: int
    corner: str
    path: Path
    status: str


def docker(args):
    try:
        return subprocess.run(["docker", *args], capture_output=True, text=True, timeout=12, check=False)
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return None


def wait_for_docker():
    print("Waiting for Docker and the earlier Tessara ASIC jobs", flush=True)
    while True:
        active = docker(["ps", "--filter", "ancestor=tessara-rv64-syn", "--format", "{{.ID}}"])
        if active is not None and active.returncode == 0 and not active.stdout.strip():
            return
        time.sleep(45)


def run_make(args, log, skip_runner):
    command = ["make", "-C", "syn", "--no-print-directory"]
    if skip_runner:
        command += ["-o", "runner"]
    print(" ".join(command + args), flush=True)
    with log.open("w") as output:
        return subprocess.run(command + args, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT).returncode == 0


def metrics(result):
    if result.status != "Complete":
        return ("—", "—", "—", "—", result.status)
    data = result.path.read_text()
    setup = re.search(r"^Setup worst slack = ([-+.\deE]+) ps", data, re.M)
    hold = re.search(r"^Hold worst slack = ([-+.\deE]+) ps", data, re.M)
    die = re.search(r"^Die area = ([.\d]+) um\^2", data, re.M)
    power = re.search(r"^\s*Total\s+(?:[-+.\deE]+\s+){3}([-+.\deE]+)", data, re.M)
    if any(value is None for value in (setup, hold, die, power)):
        return ("—", "—", "—", "—", "Incomplete report")
    setup, hold, die, power = (float(value[1]) for value in (setup, hold, die, power))
    status = "Met" if setup >= 0 and hold >= 0 else "Violated"
    return (f"{setup:+.3f}", f"{hold:+.3f}", f"{1000 * power:.3f}", f"{die / 1e6:.4f}", status)


def publish(results):
    rows = [
        "| Platform | Issue width | Target (MHz) | Corner | Setup WNS (ps) | Hold WNS (ps) | Power (mW) | Die (mm²) | Timing |",
        "|---|---:|---:|---|---:|---:|---:|---:|---|",
    ]
    for entry in results:
        values = (entry.platform, entry.issue, entry.target, entry.corner, *metrics(entry))
        rows.append("| " + " | ".join(map(str, values)) + " |")
    rows += [
        "",
        "The TC and WC reports use the same routed design and extracted RC. WC uses "
        "slow standard cells. The bundled OpenRAM and physical FakeRAM views "
        "supply nominal SRAM timing. Power uses the activity assumptions above.",
        "The PPA and step logs are under `syn/build/routed-matrix/`.",
    ]
    source = REPORT.read_text(encoding="utf-8")
    if source.count(START) != 1 or source.count(END) != 1:
        raise ValueError("docs/layout.md is missing its routed PPA report delimiters")
    head, _, rest = source.partition(START)
    _, _, tail = rest.partition(END)
    temp = REPORT.with_suffix(".md.ppa.tmp")
    temp.write_text(head + START + "\n\n" + "\n".join(rows) + "\n\n" + END + tail,
                    encoding="utf-8", newline="\n")
    temp.replace(REPORT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wait", action="store_true", help="wait for Docker without restarting it")
    parser.add_argument("--retry-global-route", action="store_true",
                        help="retry Nangate45 global routing from existing pin-access checkpoints")
    args = parser.parse_args()
    if args.wait:
        wait_for_docker()
    image = docker(["image", "inspect", "tessara-rv64-syn"])
    if image is None:
        sys.exit("Docker did not respond")
    skip_runner = image.returncode == 0
    results = []
    for platform, target, period in (("nangate45", 600, 1667), ("asap7", 800, 1250)):
        for issue in (1, 2, 4):
            work = BUILD / platform / f"i{issue}"
            route = work / "route"
            route.mkdir(parents=True, exist_ok=True)
            common = [f"PLATFORM={platform}", f"ISSUE={issue}", f"PERIOD_PS={period}"]
            # Keep this run isolated from any earlier Nangate45 synthesis processes.
            synth = [f"SYN={(work / 'synth').as_posix()}"] if platform == "nangate45" else []
            routed = all((route / name).is_file() and (route / name).stat().st_size
                         for name in ("route.odb", "chip.spef", "chip.sdc"))
            if not routed:
                start = ["FROM=netlist"]
                if (args.retry_global_route and platform == "nangate45"
                        and (route / "pins.odb").is_file()):
                    start = ["FROM=groute", "REUSE_PINS=1", "OPTS=ci 10 a2 0.5 a3 0.3 a4 0.15"]
                routed = run_make(["pnr", *common, *synth, f"OUT={route.as_posix()}",
                                   *start, "TO=finish", "JOBS=4", "THREADS=4"],
                                  work / "pnr.log", skip_runner)
            for corner in ("TC", "WC"):
                output = work / corner
                output.mkdir(exist_ok=True)
                report = output / "ppa.txt"
                status = "Routing incomplete"
                if routed:
                    done = run_make(["ppa", *common, f"CORNER={corner}", f"ROUTED={route.as_posix()}",
                                     f"PPA_OUT={output.as_posix()}"], output / "run.log", skip_runner)
                    status = "Complete" if done and report.is_file() else "PPA incomplete"
                results.append(Result(platform, issue, target, corner, report, status))
    publish(results)
    return any(entry.status != "Complete" for entry in results)


if __name__ == "__main__":
    sys.exit(main())
