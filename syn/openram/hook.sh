# usage: sh hook.sh compiler_dir [tech] [fast] [circuit]     changes a copy of the OpenRAM compiler
# tech: a missing entry of the technology file, and via2 with 70 nm as in the design rules and the LEF file (OpenRAM: 65 nm)
# fast: the faster functions of fast.py, same layout; circuit: the corrections in circuit.py
set -e; d=$1; shift
for what in "$@"; do case $what in
tech)
t="$d/../technology/freepdk45/tech/tech.py"
echo 'lef_rom_interconnect = ["metal1", "metal2", "metal3", "metal4"]' >> "$t"
python3 - "$t" <<'P'
import re, sys
s = open(sys.argv[1]).read(); s, n = re.subn(r'(add_layer\("via2",\s*width=)0\.065', r'\g<1>0.07', s)
if n != 1: sys.exit("hook.sh: no via2 of 65 nm in " + sys.argv[1])
open(sys.argv[1], "w").write(s)
P
;;
circuit)
cat >> "$d/modules/pand3.py" <<'P'
import circuit; circuit.patch_pand3(pand3, factory)
P
cat >> "$d/modules/control_logic.py" <<'P'
import circuit; circuit.patch_control(control_logic, factory, OPTS)
P
cat >> "$d/modules/sram_1bank.py" <<'P'
import circuit; circuit.patch_sram(sram_1bank)
P
cat >> "$d/modules/bank.py" <<'P'
import circuit; circuit.patch_bank(bank)
P
;;
fast)
cat >> "$d/gdsMill/gdsMill/vlsiLayout.py" <<'P'
import sys, fast; fast.patch_layout(sys.modules[__name__])
P
cat >> "$d/base/hierarchy_spice.py" <<'P'
import fast; fast.patch_net(net_spice, debug)
P
cat >> "$d/router/router.py" <<'P'
import fast; fast.patch_router(router, graph_shape, vector)
P
cat >> "$d/router/supply_router.py" <<'P'
import fast; fast.patch_supply(supply_router)
P
cat >> "$d/router/graph.py" <<'P'
import fast; fast.patch_graph(graph, graph_node, drc, snap)
P
;;
*) echo "hook.sh: unknown change $what"; exit 1;;
esac; done
