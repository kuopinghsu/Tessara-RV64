#!/bin/bash
# usage: syn/pnr/netlist.sh [synthesis dir] [output dir]
# makes the sized netlist of lv_top, the core with its memory macros, ready for the layout: netlist.v
set -e -o pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd); SYN=${1:-$ROOT/syn/build/synth}; OUT=${2:-$ROOT/syn/build/pnr}; SRAM=${SRAM:-$ROOT/syn/lib}
PDK=${PDK:-$HOME/opt/nangate}; LIB=NangateOpenCellLibrary_typical.lib; mkdir -p "$OUT"
if ! grep -qs csb0 "$SRAM/lvram.v" || ! [ -s "$SRAM/lvram.lef" ] || ! [ -s "$SRAM/lvram.lib" ]; then
  echo "ERROR: no OpenRAM macros in $SRAM: 'make -C syn sram' and 'make -C syn lib' make them"; exit 1; fi
python3 "$ROOT/syn/sta.py" "$SYN/netlist.json" "$PDK/lib/$LIB" --sram "$SRAM/lvram.lib" --sized "$SYN/sized.txt" --json "$OUT/sized.json"
cat > "$OUT/netlist.ys" <<Y
read_liberty -lib /lib45/$LIB
read_liberty -lib /sram/lvram.lib
read_json /o/sized.json
hierarchy -check -top lv_top
setundef -zero
hilomap -singleton -hicell LOGIC1_X1 Z -locell LOGIC0_X1 Z
opt_clean -purge
check -assert
tee -o /o/netlist.stat stat -liberty /lib45/$LIB -liberty /sram/lvram.lib
write_verilog -noattr -noexpr -nohex -nodec /o/netlist.v
Y
docker run --rm --network none --memory "${MEM:-6g}" --memory-swap 20g --oom-score-adj 1000 -v "$OUT":/o -v "$PDK/lib":/lib45:ro -v "$SRAM":/sram:ro tessara-rv64-tools yosys -q -l /o/netlist.log /o/netlist.ys
tail -4 "$OUT/netlist.stat"; ls -la "$OUT/netlist.v"
