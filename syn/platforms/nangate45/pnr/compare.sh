#!/bin/bash
# usage: syn/platforms/nangate45/pnr/compare.sh [first.v] [second.v] [rounds]     default: netlist.v and chip.v in syn/build/pnr_i4, _i1 or _i2 for ISSUE=1 or 2 (or in $OUT)
# Same function?  Both netlists of lv_top start from the same random state; all flip-flops, outputs and memory inputs
# must agree after one cycle.  64 states per round.  MEM: memory limit of Yosys (9g with 4 issues, else 8g), more goes to swap
set -e -o pipefail
. "$(dirname "$0")/../../../common/scripts/env.sh"; OUT=$(absolute "${OUT:-$ROOT/syn/build/pnr$VARIANT}")
A=${1:-netlist.v}; B=${2:-chip.v}; G=$ROOT/build/gate; LIB=$PDK/lib/$LIBFILE; CMP=$G/cmpgates_$HOST; mkdir -p "$G/inc"
python3 "$ROOT/sim/gate/gates.py" cells "$LIB" "$G/inc/gate_cells.h"
${CXX:-c++} -O3 -std=c++17 -I"$G/inc" -I"$ROOT/sim/gate" "$ROOT/sim/gate/compare.cpp" -o "$CMP"
for f in "$A" "$B"; do                              # one after the other: Yosys takes more than 5 GB for a netlist of 700,000 cells
  c=0; box "${MEM:-$([ $ISSUE = 4 ] && echo 9g || echo 8g)}" -v "$OUT":/o -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro "$IMAGE" yosys -q -p "read_liberty -lib /pdk/lib/NangateOpenCellLibrary_typical.lib; \
      read_liberty -lib /sram/lvram.lib; read_verilog /o/$f; hierarchy -top lv_top; write_json /o/$f.json" > "$OUT/$f.json.log" 2>&1 || c=$?
  if [ $c != 0 ]; then echo "NOT COMPARED: Yosys failed with $f, exit status $c$([ $c = 137 ] && echo ' (out of memory, see MEM)')"; tail -3 "$OUT/$f.json.log"; exit 1; fi
  python3 "$ROOT/sim/gate/gates.py" netlist "$LIB" "$OUT/$f.json" lv_top "$OUT/$f.txt"
done
"$CMP" "$OUT/$A.txt" "$OUT/$B.txt" "${3:-1000}"
