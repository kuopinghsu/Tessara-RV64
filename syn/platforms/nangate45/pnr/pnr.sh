#!/bin/bash
# usage: syn/platforms/nangate45/pnr/pnr.sh [first step] [last step]
# steps: netlist floorplan place opt cts pull limits groute route finish gds drc      results and logs in syn/build/pnr_i4 (or $OUT)
# ISSUE: 1, 2 or 4 (default) issues, part of the names of the directories: pnr_i1, pnr_i2, pnr_i4
# PERIOD_PS: clock (1667), THREADS (8), SYN: directory of the synthesis (syn/build/synth_i4), OPTS: options of a single step
# SRAM: models of the memories (syn/memory/openram/lib)
# PULL: rounds of step opt that move late gates together before the repair (2, 0 for none), ROUNDS: rounds of step pull (2)
set -e -o pipefail
. "$(dirname "$0")/../../../common/scripts/env.sh"; export THREADS=${THREADS:-8}
OUT=$(absolute "${OUT:-$ROOT/syn/build/pnr$VARIANT}"); SYN=$(absolute "${SYN:-$ROOT/syn/build/synth$VARIANT}")
PNR=$ROOT/syn/platforms/nangate45/pnr
FIRST=${1:-netlist}; LAST=${2:-drc}; on=0; mkdir -p "$OUT"
kl() { box "${MEM:-10g}" --name "lvpnr_kl_$$_$RANDOM" -v "$PNR":/syn:ro -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro -v "$OUT":/o "$IMAGE" klayout -b "$@"; }
kl_sh() { box "${MEM:-10g}" --name "lvpnr_sh_$$_$RANDOM" -v "$PNR":/syn:ro -v "$OUT":/o "$IMAGE" sh "$@"; }
trap 'c=$?; [ $c = 0 ] || { echo "step $s FAILED (exit status $c), log: $OUT/$s.log"; grep -hE "ERROR|^Error" "$OUT/$s.log" | tail -5 || true
  [ $c != 137 ] || echo "137: the container was killed, most likely because Docker had no memory left, see \"Running it\" in docs/layout.md"; }' EXIT
late() { awk '/legal: worst slack/ { v = $8 } END { print v + 0 }' "$OUT/opt.log"; }    # sum of the late paths with all cells in legal places
limit() { awk -v w="$1" 'BEGIN { l = 5 - 2000 * w; if (l > 60) l = 60; if (l < 5) l = 5; printf "%d", l }'; }     # slack in ps below which pull.py moves gates: few when little is late, or the others get worse
main() {                                           # a function, so that bash has read all of it before the first step starts
for s in netlist floorplan place opt cts pull limits groute route finish gds drc; do
  [ $s = "$FIRST" ] && on=1; [ $on = 1 ] || continue
  echo "== $s  $(date +%H:%M:%S)"
  case $s in
    netlist) bash "$PNR/netlist.sh" "$SYN" "$OUT" > "$OUT/$s.log" 2>&1 ;;
    gds)     kl -r /syn/gds.py -rd def=/o/chip.def -rd out=/o/chip.gds > "$OUT/$s.log" 2>&1
             kl -r /syn/shot.py -rd gds=/o/chip.gds -rd png=/o/chip.png >> "$OUT/$s.log" 2>&1 ;;
    drc)     mkdir -p "$OUT/drc"; python3 "$PNR/drc_deck.py" "$PDK/drc/FreePDK45.lydrc" "$OUT/drc" 1
             kl -r /syn/drc_split.py > "$OUT/$s.log" 2>&1; kl_sh /syn/drc_win.sh $THREADS >> "$OUT/$s.log" 2>&1       # devices and wires
             python3 "$PNR/drc_count.py" "$OUT/drc/win/windows.txt" "$OUT"/drc/win/*.lyrdb > "$OUT/drc.txt"
             kl -r /o/drc/antenna.lydrc -rd in_gds=/o/chip.gds -rd report_file=/o/drc/antenna.lyrdb > "$OUT/drc/antenna.log" 2>&1
             python3 "$PNR/drc_count.py" "$OUT/drc/antenna.lyrdb" >> "$OUT/drc.txt"
             if grep -q _ANTENNA "$OUT/drc.txt"; then echo "antenna rule:" >> "$OUT/drc.txt"; kl -r /syn/antenna.py | grep -v UNITS >> "$OUT/drc.txt"; fi
             cat "$OUT/drc.txt" ;;
    opt)     case " ${OPTS:-} " in *" to "* | *" from "*) bash "$PNR/or.sh" opt.tcl "$OUT" > "$OUT/$s.log" 2>&1 ;; *) o=${OPTS:-}
             { OPTS="$o to d" bash "$PNR/or.sh" opt.tcl "$OUT"; best=$(late)
             k=0; while [ $((k += 1)) -le "${PULL:-2}" ]; do # closer together what is late, before the repair makes gates larger; a round counts if the sum gets smaller
               OPTS="pull place_d ideal 1" bash "$PNR/or.sh" pull_dump.tcl "$OUT"; python3 "$PNR/pull.py" "$OUT"
               OPTS="pull place_d ideal 1 repair 0 save place_p" bash "$PNR/or.sh" pull.tcl "$OUT"
               sum=$(late); echo "round $k before the repair: sum of the late paths $sum ns, before $best ns"
               awk -v a="$sum" -v b="$best" 'BEGIN { exit !(a > b) }' || break
               best=$sum; mv -f "$OUT/place_p.odb" "$OUT/place_d.odb"
             done; rm -f "$OUT/place_p.odb"
             OPTS="$o from d" bash "$PNR/or.sh" opt.tcl "$OUT"; } > "$OUT/$s.log" 2>&1 ;; esac ;;
    pull)    src=cts; best=$(awk '/step finished: worst slack/ { w = $6 } END { print w + 0 }' "$OUT/cts.log"); ln -f "$OUT/cts.odb" "$OUT/pull_best.odb"      # no worse than before
             for k in $(seq "${ROUNDS:-2}"); do        # closer together what is late; the best round counts
               OPTS="pull $src" bash "$PNR/or.sh" pull_dump.tcl "$OUT"; python3 "$PNR/pull.py" "$OUT" "$(limit "$best")"
               OPTS="pull $src" bash "$PNR/or.sh" pull.tcl "$OUT"; src=pull
               ws=$(awk '/step finished: worst slack/ { w = $6 } END { print w }' "$OUT/$s.log")
               if awk -v a="$ws" -v b="$best" 'BEGIN { exit !(a > b) }'; then best=$ws; ln -f "$OUT/pull.odb" "$OUT/pull_best.odb"; more=1; else more=0; fi
               rm -f "$OUT/pull.odb"; cp "$OUT/pull_best.odb" "$OUT/pull.odb"; echo "round $k: $ws ns, best so far $best ns"
               [ $more = 1 ] || break                                         # the next round would start from the same layout
             done > "$OUT/$s.log" 2>&1; rm -f "$OUT/pull_best.odb" ;;
    groute)  : > "$OUT/$s.log"
             if [ "${REUSE_PINS:-0}" != 1 ]; then
               OPTS="$OPTS only pins" bash "$PNR/or.sh" groute.tcl "$OUT" >> "$OUT/$s.log" 2>&1
             fi
             OPTS="$OPTS from pins" bash "$PNR/or.sh" groute.tcl "$OUT" >> "$OUT/$s.log" 2>&1
             bash "$PNR/or.sh" gtime.tcl "$OUT" >> "$OUT/$s.log" 2>&1 ;;
    limits)  n=0; o=${OPTS:-}; : > "$OUT/$s.log"         # exit status 3: again from limits.odb, in a new process
             while c=0; OPTS="$o" bash "$PNR/or.sh" $s.tcl "$OUT" >> "$OUT/$s.log" 2>&1 || c=$?; [ $c = 3 ] && [ $n -lt 4 ]; do
               r=$(grep -c 'over a limit after round' "$OUT/$s.log" || true); o="${OPTS:-} from limits moves 0 round $r"; n=$((n + 1))
               if grep -q 'the best state was an earlier one' "$OUT/$s.log"; then o="$o early 0"; fi; done   # or the same change comes again
             [ $c = 0 ] || exit $c ;;
    *)       bash "$PNR/or.sh" $s.tcl "$OUT" > "$OUT/$s.log" 2>&1 ;;
  esac
  grep -hE '^\[[0-9:]{8}\]|^\[ERROR' "$OUT/$s.log" || true
  if [ $s = "$LAST" ]; then break; fi
done; }
main; exit 0
