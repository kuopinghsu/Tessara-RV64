#!/bin/bash
# usage: syn/platforms/nangate45/pnr/netlist.sh [synthesis dir] [output dir]
# makes the sized netlist of lv_top, the core with its memory macros, ready for the layout: netlist.v
set -e -o pipefail
. "$(dirname "$0")/../../../common/scripts/env.sh"; SYN=$(absolute "${1:-$ROOT/syn/build/synth$VARIANT}"); OUT=$(absolute "${2:-$ROOT/syn/build/pnr$VARIANT}"); LIB=$LIBFILE; mkdir -p "$OUT"
if [ -f "$SYN/core.txt" ] && ! grep -qw "ISSUE=$ISSUE" "$SYN/core.txt"; then echo "ERROR: ISSUE=$ISSUE, but $SYN has the core $(cat "$SYN/core.txt")"; exit 1; fi
if ! grep -qs csb0 "$SRAM/lvram.v" || ! [ -s "$SRAM/lvram.lef" ] || ! [ -s "$SRAM/lvram.lib" ]; then
  echo "ERROR: no OpenRAM macros in $SRAM: 'make -C syn sram' and 'make -C syn lib' make them"; exit 1; fi
python3 "$ROOT/syn/common/scripts/sta.py" "$SYN/netlist.json" "$PDK/lib/$LIB" --sram "$SRAM/lvram.lib" --sized "$SYN/sized.txt" --json "$OUT/sized.json"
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
box "${MEM:-$([ $ISSUE = 4 ] && echo 9g || echo 6g)}" -v "$OUT":/o -v "$PDK/lib":/lib45:ro -v "$SRAM":/sram:ro $TOOLS yosys -q -l /o/netlist.log /o/netlist.ys
tail -4 "$OUT/netlist.stat"; ls -la "$OUT/netlist.v"
