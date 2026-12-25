#!/bin/bash
# usage: syn/pnr/compare.sh [first.v] [second.v] [rounds]     default: netlist.v and chip.v in syn/build/pnr (or $OUT)
# Same function?  Both netlists of lv_top start from the same random state; all flip-flops, outputs and memory inputs
# must agree after one cycle.  64 states per round.
set -e -o pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd); OUT=${OUT:-$ROOT/syn/build/pnr}; PDK=${PDK:-$HOME/opt/nangate}; SRAM=${SRAM:-$ROOT/syn/lib}; IMAGE=${IMAGE:-ghcr.io/librelane/librelane:3.0.4}
A=${1:-netlist.v}; B=${2:-chip.v}; G=$ROOT/build/gate; LIB=$PDK/lib/NangateOpenCellLibrary_typical.lib; mkdir -p "$G/inc"
python3 "$ROOT/sim/gate/gates.py" cells "$LIB" "$G/inc/gate_cells.h"
c++ -O3 -std=c++17 -I"$G/inc" -I"$ROOT/sim/gate" "$ROOT/sim/gate/compare.cpp" -o "$G/cmpgates"
pids=; for f in "$A" "$B"; do
  ( docker run --rm --network none --memory 5g --memory-swap 5g --oom-score-adj 1000 -v "$OUT":/o -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro "$IMAGE" yosys -q -p "read_liberty -lib /pdk/lib/NangateOpenCellLibrary_typical.lib; \
      read_liberty -lib /sram/lvram.lib; read_verilog /o/$f; hierarchy -top lv_top; write_json /o/$f.json" > "$OUT/$f.json.log" 2>&1 || { tail -3 "$OUT/$f.json.log"; exit 1; }
    python3 "$ROOT/sim/gate/gates.py" netlist "$LIB" "$OUT/$f.json" lv_top "$OUT/$f.txt" ) & pids="$pids $!"
done; for p in $pids; do wait $p; done
"$G/cmpgates" "$OUT/$A.txt" "$OUT/$B.txt" "${3:-1000}"
