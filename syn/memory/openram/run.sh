#!/bin/bash
# usage: syn/memory/openram/run.sh [macro ...]     makes the SRAM macros of lv_top with OpenRAM and simulates them, in Docker without network
# Results in syn/build/openram/<macro> (or $OUT/<macro>); export.py makes syn/memory/openram/lib from them.  A macro that is finished is kept:
# FORCE=1 makes it again.  OPENRAM: the OpenRAM tree, mounted read-only (~/opt/OpenRAM); JOBS: macros at a time (4);
# RUNS: circuit simulations as period:high:load in ns and fF.  The slow clock gives the delays; the fast one with a short high phase
# is the one of the chip: the data start with the falling edge, and the largest macros need 0.94 ns from there.
# The last one has the clock high for longer: the clock tree makes this phase up to 0.05 ns longer, and the low one shorter.
# PROF: options for Python, such as "-m cProfile -o prof"
set -e -o pipefail
. "$(dirname "$0")/../../common/scripts/env.sh"; OPENRAM=${OPENRAM:-$HOME/opt/OpenRAM}; OUT=$(absolute "${OUT:-$ROOT/syn/build/openram}"); RUNS=${RUNS:-2.4:1.2:10 2.4:1.2:60 1.667:0.6:10 1.667:0.66:10}
[ -d "$OPENRAM/compiler" ] || { echo "OpenRAM source tree missing at $OPENRAM. Set OPENRAM to its checkout directory." >&2; exit 1; }
docker image inspect tessara-rv64-openram > /dev/null 2>&1 || docker build -t tessara-rv64-openram "$ROOT/syn/memory/openram"
layout() {
  mkdir -p "$OUT/$1"; rm -f "$OUT/$1/$1.v"                                      # its last file: tells that a macro is finished
  box 3g --name "lvram_$1_$$" -v "$OPENRAM":/openram:ro -v "$ROOT/syn/memory/openram":/cfg:ro -v "$OUT/$1":/out tessara-rv64-openram sh -c '
    mkdir -p /tmp/o/openram; cp -r /openram/compiler /openram/technology /openram/*.py /openram/VERSION /tmp/o/openram/
    cd /tmp/o/openram; export OPENRAM_HOME=$PWD/compiler OPENRAM_TECH=$PWD/technology PYTHONPATH=$PWD/compiler:$PWD:/cfg OPENRAM_TMP=/tmp/work PYTHONHASHSEED=0; mkdir -p /tmp/work
    sh /cfg/hook.sh compiler tech fast circuit || exit 1
    python3 /cfg/macros.py config '"$1"' /out > /out/cfg_'"$1"'.py; cd /out; python3 '"$PROF"' /tmp/o/openram/sram_compiler.py cfg_'"$1"'.py' > "$OUT/$1/run.log" 2>&1
}
one() {
  other=$(docker ps --filter "name=lvram_$1_" --format '{{.Names}}' | head -1)
  if [ -n "$other" ]; then echo "$1: is being made already, container $other"; return 1; fi
  if [ -z "$FORCE" ] && python3 "$ROOT/syn/memory/openram/macros.py" made "$1" "$OUT/$1"; then echo "$1: layout exists"
  else layout "$1" || { echo "$1: OpenRAM failed"; tail -4 "$OUT/$1/run.log"; return 1; }; fi
  echo "$1: $(grep -oE 'SIZE [0-9.]+ BY [0-9.]+' "$OUT/$1/$1.lef" | tail -1)"
  for x in $RUNS; do
    IFS=: read -r t h l <<< "$x"; r=$OUT/$1/char/$1_${t}_${h}_$l.json
    if [ -n "$FORCE" ] || ! python3 "$ROOT/syn/memory/openram/export.py" -c "$OUT/$1/$1.sp" "$r"; then OUT=$OUT bash "$ROOT/syn/memory/openram/char.sh" "$1" "$t" "$h" "$l" | head -1; fi
    grep -q '^ "ok": true' "$r" || { echo "$1: wrong data in the circuit simulation, see $r"; return 1; }
  done
}
export -f one layout box; export ROOT OPENRAM OUT PROF FORCE RUNS
{ [ $# -gt 0 ] && printf '%s\n' "$@" || python3 "$ROOT/syn/memory/openram/macros.py" names; } | xargs -P "${JOBS:-4}" -n 1 bash -c 'set -o pipefail; one "$1"' _
