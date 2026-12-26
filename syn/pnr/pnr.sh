#!/bin/bash
# usage: syn/pnr/pnr.sh [first step] [last step]
# steps: netlist floorplan place opt cts pull limits groute route finish gds drc      results and logs in syn/build/pnr (or $OUT)
# PERIOD_PS: clock (1667), THREADS (8), SYN: directory of the synthesis (syn/build/synth), OPTS: options of a single step
# SRAM: models of the memories (syn/lib), made only if they are missing
set -e -o pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd); export PERIOD_PS=${PERIOD_PS:-1667} THREADS=${THREADS:-8}
OUT=${OUT:-$ROOT/syn/build/pnr}; SYN=${SYN:-$ROOT/syn/build/synth}; export SRAM=${SRAM:-$ROOT/syn/lib}; PDK=${PDK:-$HOME/opt/nangate}; IMAGE=${IMAGE:-ghcr.io/librelane/librelane:3.0.4}
FIRST=${1:-netlist}; LAST=${2:-drc}; on=0; mkdir -p "$OUT"
kl() { docker run --rm --network none --name "lvpnr_kl_$$_$RANDOM" -v "$ROOT/syn/pnr":/syn:ro -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro -v "$OUT":/o "$IMAGE" klayout -b "$@"; }
kl_sh() { docker run --rm --network none --name "lvpnr_sh_$$_$RANDOM" --memory "${MEM:-10g}" --memory-swap 20g --oom-score-adj 1000 -v "$ROOT/syn/pnr":/syn:ro -v "$OUT":/o "$IMAGE" sh "$@"; }
trap 'c=$?; [ $c = 0 ] || { echo "step $s FAILED (exit status $c), log: $OUT/$s.log"; grep -hE "ERROR|^Error" "$OUT/$s.log" | tail -5; }' EXIT
main() {                                           # a function, so that bash has read all of it before the first step starts
for s in netlist floorplan place opt cts pull limits groute route finish gds drc; do
  [ $s = "$FIRST" ] && on=1; [ $on = 1 ] || continue
  echo "== $s  $(date +%H:%M:%S)"
  case $s in
    netlist) "$ROOT/syn/pnr/netlist.sh" "$SYN" "$OUT" > "$OUT/$s.log" 2>&1 ;;
    gds)     kl -r /syn/gds.py -rd def=/o/chip.def -rd out=/o/chip.gds > "$OUT/$s.log" 2>&1
             kl -r /syn/shot.py -rd gds=/o/chip.gds -rd png=/o/chip.png >> "$OUT/$s.log" 2>&1 ;;
    drc)     mkdir -p "$OUT/drc"; python3 "$ROOT/syn/pnr/drc_deck.py" "$PDK/drc/FreePDK45.lydrc" "$OUT/drc" 1
             kl -r /syn/drc_split.py > "$OUT/$s.log" 2>&1; kl_sh /syn/drc_win.sh $THREADS >> "$OUT/$s.log" 2>&1       # devices and wires
             python3 "$ROOT/syn/pnr/drc_count.py" "$OUT/drc/win/windows.txt" "$OUT"/drc/win/*.lyrdb > "$OUT/drc.txt"
             kl -r /o/drc/antenna.lydrc -rd in_gds=/o/chip.gds -rd report_file=/o/drc/antenna.lyrdb > "$OUT/drc/antenna.log" 2>&1
             python3 "$ROOT/syn/pnr/drc_count.py" "$OUT/drc/antenna.lyrdb" >> "$OUT/drc.txt"
             if grep -q _ANTENNA "$OUT/drc.txt"; then echo "antenna rule:" >> "$OUT/drc.txt"; kl -r /syn/antenna.py | grep -v UNITS >> "$OUT/drc.txt"; fi
             cat "$OUT/drc.txt" ;;
    pull)    src=cts; best=-999; for k in $(seq "${ROUNDS:-2}"); do        # closer together what is late; the best round counts
               OPTS="pull $src" "$ROOT/syn/pnr/or.sh" pull_dump.tcl "$OUT"; python3 "$ROOT/syn/pnr/pull.py" "$OUT"
               OPTS="pull $src" "$ROOT/syn/pnr/or.sh" pull.tcl "$OUT"; src=pull
               ws=$(awk '/step finished: worst slack/ { w = $6 } END { print w }' "$OUT/$s.log")
               if awk -v a="$ws" -v b="$best" 'BEGIN { exit !(a > b) }'; then best=$ws; ln -f "$OUT/pull.odb" "$OUT/pull_best.odb"; fi
               rm -f "$OUT/pull.odb"; cp "$OUT/pull_best.odb" "$OUT/pull.odb"; echo "round $k: $ws ns, best so far $best ns"
             done > "$OUT/$s.log" 2>&1; rm -f "$OUT/pull_best.odb" ;;
    groute)  OPTS="$OPTS only pins" "$ROOT/syn/pnr/or.sh" groute.tcl "$OUT" > "$OUT/$s.log" 2>&1
             OPTS="$OPTS from pins" "$ROOT/syn/pnr/or.sh" groute.tcl "$OUT" >> "$OUT/$s.log" 2>&1
             "$ROOT/syn/pnr/or.sh" gtime.tcl "$OUT" >> "$OUT/$s.log" 2>&1 ;;
    *)       "$ROOT/syn/pnr/or.sh" $s.tcl "$OUT" > "$OUT/$s.log" 2>&1 ;;
  esac
  grep -hE '^\[[0-9:]{8}\]|^\[ERROR' "$OUT/$s.log" || true
  if [ $s = "$LAST" ]; then break; fi
done; }
main; exit 0
