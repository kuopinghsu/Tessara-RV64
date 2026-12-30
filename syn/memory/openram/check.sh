#!/bin/bash
# usage: syn/memory/openram/check.sh [dir]     makes small macros with the original functions of OpenRAM and with those of fast.py and compares the files
# (both with the correction in circuit.py)
set -o pipefail; . "$(dirname "$0")/../../common/scripts/env.sh"; HERE=$(cd "$(dirname "$0")" && pwd); OPENRAM=${OPENRAM:-$HOME/opt/OpenRAM}; OUT=${1:-$ROOT/syn/build/openram/check}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
make_one() { # name words bits write_size ports words_per_row fast
  d=$OUT/$1_$7; mkdir -p "$d"
  box 2g --name "lvram_check_$1_$7_$$" -v "$OPENRAM":/openram:ro -v "$HERE":/cfg:ro -v "$d":/out tessara-rv64-openram sh -c '
    mkdir -p /tmp/o/openram; cp -r /openram/compiler /openram/technology /openram/*.py /openram/VERSION /tmp/o/openram/
    cd /tmp/o/openram; export OPENRAM_HOME=$PWD/compiler OPENRAM_TECH=$PWD/technology PYTHONPATH=$PWD/compiler:$PWD:/cfg OPENRAM_TMP=/tmp/work PYTHONHASHSEED=0; mkdir -p /tmp/work
    sh /cfg/hook.sh compiler tech circuit || exit 1; if [ "$7" = fast ]; then sh /cfg/hook.sh compiler fast && echo "fast functions: $(grep -rl "fast.patch_" compiler | wc -l)"; fi
    python3 -B -c "import macros, sys; a=sys.argv; macros.MACROS[a[1]] = (int(a[2]), int(a[3]), int(a[4]), a[5], int(a[6])); print(macros.config(a[1], \"/out\"))" "$@" > /out/cfg_$1.py
    cd /out; python3 -B /tmp/o/openram/sram_compiler.py cfg_$1.py' _ "$@" > "$d/run.log" 2>&1; }
cmp_one() { make_one "$@" orig & make_one "$@" fast & wait; python3 - "$OUT/$1_orig/$1" "$OUT/$1_fast/$1" <<'P'
import re, struct, sys
def gds(f):
    b = open(f, "rb").read(); i = 0; out = []
    while i + 4 <= len(b):
        n, t = struct.unpack(">HH", b[i:i + 4])
        if n < 4: break
        if t not in (0x0102, 0x0502): out.append(b[i:i + n])                 # these hold dates
        i += n
    return out
def sp(f):                                                                   # the order of the subcircuits follows a set of objects: compare their contents
    t = open(f).read(); p = r"^\.SUBCKT (\S+)\n(.*?)^\.ENDS[^\n]*"; return sorted(re.findall(p, t, re.S | re.M)), sorted(re.sub(p, "", t, flags=re.S | re.M).split())
a, b = sys.argv[1:]; name = a.split("/")[-1]; res = []
try:
    x, y = gds(a + ".gds"), gds(b + ".gds"); res.append("gds %s (%d records)" % ("same" if x == y else "DIFFERENT", len(x)))
    res.append("lef " + ("same" if open(a + ".lef").read() == open(b + ".lef").read() else "DIFFERENT"))
    for e in (".sp", ".lvs.sp"): x, y = sp(a + e), sp(b + e); res.append("%s %s (%d subcircuits)" % (e[1:], "same" if x == y else "DIFFERENT", len(x[0])))
except OSError as e: res.append("MISSING " + str(e))
t = [re.findall(r"\*\* End: ([\d.]+)", open(f.rsplit("/", 1)[0] + "/run.log").read()) for f in (a, b)]
if "fast functions: 5" not in open(b.rsplit("/", 1)[0] + "/run.log").read(): res.append("fast.py WAS NOT USED")
print("%-8s %s; seconds original %s, fast %s" % (name, ", ".join(res), t[0], t[1]))
P
}
if [ -n "$2" ]; then shift; cmp_one "$@"                                      # one macro: check.sh dir name words bits write_size ports words_per_row
else cmp_one c1rw 16 8 0 1rw 1 & cmp_one c1rwm 32 16 8 1rw 2 & cmp_one c1r1w 16 8 0 1r1w 1 & wait; fi
