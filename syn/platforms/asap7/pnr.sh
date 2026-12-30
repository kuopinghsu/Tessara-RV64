#!/bin/bash
# Detailed placement, clock tree, routing and extraction using ORFS ASAP7 abstracts.
set -e -o pipefail
. "$(dirname "$0")/../../common/scripts/env.sh"
first=${1:-netlist}
last=${2:-finish}
PS=${3:-500}
JOBS=${4:-4}
OUT=$(absolute "${OUT:-$ROOT/syn/build/asap7/pnr$VARIANT}")
SYN=$(absolute "${SYN:-$ROOT/syn/build/asap7/synth${VARIANT}_${PS}ps}")
PDK=$(absolute "$PDK")
route_corner=${ASAP7_ROUTE_CORNER:-WC}
period=${PERIOD_PS:-1250}
threads=${THREADS:-4}
memory=${MEM:-12g}
steps=(netlist floorplan place cts groute route finish)
case " ${steps[*]} " in *" $first "*) ;; *) echo "Unknown ASAP7 start step: $first" >&2; exit 1 ;; esac
case " ${steps[*]} " in *" $last "*) ;; *) echo "Unknown ASAP7 end step: $last" >&2; exit 1 ;; esac
case $route_corner in TC|WC) ;; *) echo "ASAP7_ROUTE_CORNER must be TC or WC" >&2; exit 1 ;; esac
mkdir -p "$OUT"

if [ "$first" != netlist ]; then
    # A resume must use the checkpoint's original period, floorplan and cells.
    read -r period route_corner < "$OUT/route-config.txt"
fi

started=0
for step in "${steps[@]}"; do
    if [ "$step" = "$last" ] && [ "$started" = 0 ] && [ "$step" != "$first" ]; then
        echo "ASAP7 end step $last precedes start step $first" >&2
        exit 1
    fi
    [ "$step" != "$first" ] || started=1
    [ "$started" = 1 ] || continue
    echo "== ASAP7 $step $(date +%H:%M:%S)"
    if [ "$step" = netlist ]; then
        rm -f "$OUT/route-config.txt" "$OUT/chip.sdc" "$OUT/chip.spef" "$OUT/fakeram-corner.txt"
        for file in elab.il lv_top.v core.txt; do
            [ -s "$SYN/$file" ] || { echo "Missing synthesis input $SYN/$file" >&2; exit 1; }
        done
        cp "$SYN/core.txt" "$OUT/"
        printf 'set_driving_cell BUFx2_ASAP7_75t_R\nset_load 5.0 [all_outputs]\n' > "$OUT/abc.constr"
        python3 "$ROOT/syn/platforms/asap7/liberty.py" "$PDK" "$OUT" --corner TT
        mv "$OUT/cells.lib" "$OUT/stdcell_TC.lib"
        python3 "$ROOT/syn/platforms/asap7/liberty.py" "$PDK" "$OUT" --corner SS
        mv "$OUT/cells.lib" "$OUT/stdcell_WC.lib"
        python3 "$ROOT/syn/memory/fakeram/physical.py" "$PDK" "$OUT"
        printf 'nominal\n' > "$OUT/fakeram-corner.txt"
        box "$memory" -e ABC -e PLATFORM -e ASAP7_PHYSICAL=1 \
            -v "$SYN":/mapped:ro -v "$OUT":/out -v "$ROOT/syn":/syn:ro "$TOOLS" \
            python3 /syn/common/scripts/flow.py "$PS" "$JOBS" /out/stdcell_TC.lib > "$OUT/$step.log" 2>&1 ||
            { tail -30 "$OUT/$step.log" >&2; exit 1; }
        printf '%s %s\n' "$period" "$route_corner" > "$OUT/route-config.txt"
    else
        box "$memory" -e STEP="$step" -e PERIOD_PS="$period" -e ROUTE_CORNER="$route_corner" \
            -e THREADS="$threads" -v "$PDK":/pdk:ro -v "$OUT":/out -v "$ROOT/syn":/syn:ro \
            "$IMAGE" openroad -exit -no_splash /syn/platforms/asap7/pnr.tcl > "$OUT/$step.log" 2>&1 ||
            { tail -30 "$OUT/$step.log" >&2; exit 1; }
    fi
    case $step in
        netlist) artifact=netlist.v ;;
        finish) artifact=chip.spef ;;
        *) artifact=$step.odb ;;
    esac
    [ -s "$OUT/$artifact" ] || { echo "ASAP7 $step did not write $OUT/$artifact" >&2; exit 1; }
    [ "$step" != "$last" ] || break
done
