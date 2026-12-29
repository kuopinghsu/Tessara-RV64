#!/bin/bash
# usage: syn/synth.sh [clock period in ps] [parallel jobs]      results in syn/build/synth_i4, _i1 or _i2 for ISSUE=1 or 2 (or in $OUT)
# Top level: rtl/lv_top.sv, the core with its memory macros.  The macros stay black boxes; their timing comes from syn/lib when
# that has the OpenRAM macros, before that from a provisional model (openram/export.py -p).
# WIRE: wire capacitance per fanout in fF (3), SIZE_TIME: limit for the gate sizing in seconds (60)
# ISSUE, BTB, SQ, SB, ROB, OOO, DC: options of the core as for make, see docs/benchmarks.md
# SV2V: sv2v of this computer; without it the one of the image tessara-rv64-sv2v (make -C syn tools) runs in a container
# HIGH: time in ns from the rising to the falling clock edge, where the memories start to read (0.6, see "Clock" in docs/layout.md)
# MEM: memory limit of a container (6g), more goes to swap.  If Docker runs out of memory, it stops these containers before any other one.
set -e -o pipefail
. "$(dirname "$0")/env.sh"; OUT=$(absolute "${OUT:-$ROOT/syn/build/synth$VARIANT}"); RTL=$(absolute "${RTL:-$ROOT/rtl}"); PS=${1:-800}; JOBS=${2:-4}
LIBDIR=${LIBDIR:-$PDK/lib}; LIB=$LIBDIR/$LIBFILE; WIRE=${WIRE:-3}; HIGH=${HIGH:-0.6}; M=${MEM:-6g}
DEF="-DLV_ISSUE=$ISSUE ${BTB:+-DLV_BTB_N=$BTB} ${SQ:+-DLV_SQ_N=$SQ} ${SB:+-DLV_SB_N=$SB} ${ROB:+-DLV_ROB_N=$ROB} ${OOO:+-DLV_OOO=$OOO} ${DC:+-DLV_DC_WAYS=$((DC / 4))}"
mkdir -p "$OUT/lib"; rm -f "$OUT/timing.txt"; echo "$DEF" | sed "s/-DLV_//g; s/  */ /g; s/ $//" > "$OUT/core.txt"; echo "core: $(cat "$OUT/core.txt")"
if grep -qs csb0 "$SRAM/lvram.v"; then cp "$SRAM/lvram.lib" "$SRAM/lvram.v" "$OUT/lib/"; echo "memories: $SRAM" > "$OUT/memories.txt"
else python3 "$ROOT/syn/openram/export.py" -p "$OUT/lib" > "$OUT/memories.txt"; fi
cat "$OUT/memories.txt"
if [ -n "$SV2V" ]; then (cd "$RTL" && "$SV2V" -DSYNTHESIS $DEF --top=lv_top $(cat files.f) lv_top.sv "$OUT/lib/lvram.v") > "$OUT/lv_top.v"
else box $M -e DEF="$DEF" --platform linux/amd64 -v "$RTL":/rtl:ro -v "$OUT/lib":/sram:ro "$SV2V_IMAGE" sh -c \
  'cd /rtl && sv2v -DSYNTHESIS $DEF --top=lv_top $(cat files.f) lv_top.sv /sram/lvram.v' > "$OUT/lv_top.v"; fi
# a cast like W'(1 << i) keeps the sign: as an index it is negative for Yosys, which then connects anything, and not for Verilator
if grep -nE '\[[ (]*sv2v_cast_[0-9A-Za-z]+_signed\(' "$OUT/lv_top.v"; then echo 'signed index, see the choice of the way in rtl/lv_icache.sv'; exit 1; fi
# x[p + 2'(a)] of an array of vectors becomes x[(p + a) * W +: W]: the sum has 32 bits there and does not wrap as in SystemVerilog
if grep -nE '\[\([a-z]\w*(\[[^]]*\])? [+-] sv2v_cast_[0-9A-Za-z_]+\([^()]*\)\) \* ' "$OUT/lv_top.v" | cut -c1-160; then echo 'index that does not wrap, see the training queue in rtl/lv_bpu.sv'; exit 1; fi
# {a[i], b[i]} <= x, where i is a signal and not the variable of a loop: Yosys stops after a long time with "Async reset yields non-constant value"
if grep -nE '^[[:space:]]*\{[^=]*\[[a-z_][A-Za-z0-9_]+[^=]*\} *<?= ' "$OUT/lv_top.v" | cut -c1-160; then echo 'several elements on the left side of one assignment: write one for each of them'; exit 1; fi
printf 'set_driving_cell BUF_X2\nset_load 5.0 [all_outputs]\n' > "$OUT/abc.constr"
# elaboration with a newer Yosys: opt_hier takes constants and unused outputs across the module boundaries
# (it does not accept the empty connections of open ports: sed drops them)
printf '%s\n' 'read_verilog -sv /out/lv_top.v' 'blackbox lvram_*' 'hierarchy -check -top lv_top' proc opt_clean opt_expr 'write_rtlil /out/elab0.il' > "$OUT/elab0.ys"
printf '%s\n' 'read_rtlil /out/elab1.il' opt_hier opt_clean opt_expr opt_hier 'opt_clean -purge' \
  'setattr -mod -unset src' 'setattr -unset src' 'write_rtlil /out/elab.il' > "$OUT/elab.ys"
ys() { box $M -v "$OUT":/out "$IMAGE" yosys -q -l "/out/$1.log" "/out/$1.ys" > "$OUT/$1.txt" 2>&1 || { tail -5 "$OUT/$1.txt"; exit 1; }; }
ys elab0; if grep 'out of bounds' "$OUT/elab0.txt"; then echo 'Yosys would connect the wrong bits, see mline in rtl/lv_dcache.sv'; exit 1; fi
sed '/^    connect .* { }$/d' "$OUT/elab0.il" > "$OUT/elab1.il"; ys elab
box $M -e ABC -v "$OUT":/out -v "$ROOT/syn":/syn:ro -v "$LIBDIR":/lib45:ro $TOOLS python3 /syn/flow.py "$PS" "$JOBS"
sta() { python3 "$ROOT/syn/sta.py" "$OUT/netlist.json" "$LIB" --sram "$OUT/lib/lvram.lib" --high "$HIGH" --wire "$WIRE" "$@"; }
SIZE=$OUT/size_$HOST; [ "$SIZE" -nt "$ROOT/syn/size.cpp" ] || ${CXX:-c++} -O3 -ffast-math -std=c++17 "$ROOT/syn/size.cpp" -o "$SIZE"
sta --export "$OUT/design.txt"
"$SIZE" "$OUT/design.txt" "$OUT/sized.txt" "${SIZE_TIME:-60}" "$WIRE"
sta --sized "$OUT/sized.txt" --paths 12 --groups 400 > "$OUT/timing.new"; mv "$OUT/timing.new" "$OUT/timing.txt"
cat "$OUT/memories.txt"; head -4 "$OUT/timing.txt"; python3 "$ROOT/syn/pairs.py" "$OUT/timing.txt" 45
