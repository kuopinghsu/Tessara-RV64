#!/bin/bash
# usage: syn/pnr/compare.sh [first.v] [second.v] [rounds]     default: netlist.v and chip.v in syn/build/pnr (or $OUT)
# Same function?  Both netlists of lv_top start from the same random state; all flip-flops, outputs and memory inputs
# must agree after one cycle.  64 states per round.  MEM: memory limit of Yosys (8g), more goes to swap
set -e -o pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd); OUT=${OUT:-$ROOT/syn/build/pnr}; PDK=${PDK:-$HOME/opt/nangate}; SRAM=${SRAM:-$ROOT/syn/lib}; IMAGE=${IMAGE:-ghcr.io/librelane/librelane:3.0.4}
A=${1:-netlist.v}; B=${2:-chip.v}; G=$ROOT/build/gate; LIB=$PDK/lib/NangateOpenCellLibrary_typical.lib; mkdir -p "$G/inc"
python3 "$ROOT/sim/gate/gates.py" cells "$LIB" "$G/inc/gate_cells.h"
c++ -O3 -std=c++17 -I"$G/inc" -I"$ROOT/sim/gate" "$ROOT/sim/gate/compare.cpp" -o "$G/cmpgates"
for f in "$A" "$B"; do                              # one after the other: Yosys takes more than 5 GB for a netlist of 700,000 cells
  c=0; docker run --rm --network none --memory "${MEM:-8g}" --memory-swap 20g --oom-score-adj 1000 -v "$OUT":/o -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro "$IMAGE" yosys -q -p "read_liberty -lib /pdk/lib/NangateOpenCellLibrary_typical.lib; \
      read_liberty -lib /sram/lvram.lib; read_verilog /o/$f; hierarchy -top lv_top; write_json /o/$f.json" > "$OUT/$f.json.log" 2>&1 || c=$?
  if [ $c != 0 ]; then echo "NOT COMPARED: Yosys failed with $f, exit status $c$([ $c = 137 ] && echo ' (out of memory, see MEM)')"; tail -3 "$OUT/$f.json.log"; exit 1; fi
  python3 "$ROOT/sim/gate/gates.py" netlist "$LIB" "$OUT/$f.json" lv_top "$OUT/$f.txt"
done
"$G/cmpgates" "$OUT/$A.txt" "$OUT/$B.txt" "${3:-1000}"
