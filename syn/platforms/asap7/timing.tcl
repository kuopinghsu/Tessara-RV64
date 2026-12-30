set cells [expr {[info exists ::env(CELLS_LIB)] ? $::env(CELLS_LIB) : "/out/lib/cells.lib"}]
set netlist [expr {[info exists ::env(NETLIST)] ? $::env(NETLIST) : "/out/netlist.v"}]
set corner [expr {[info exists ::env(CORNER)] ? $::env(CORNER) : "TT"}]
set vt [expr {[info exists ::env(VT)] ? $::env(VT) : "RVT"}]
set suffix [dict get {RVT R LVT L SLVT SL} $vt]
set pvt [dict get {TT {0.70 V, 25 C} SS {0.63 V, 100 C}} $corner]
read_liberty $cells
read_liberty /out/lib/lvram.lib
read_verilog $netlist
link_design lv_top
set_cmd_units -time ps -capacitance fF
set period $::env(PS)
set driver BUFx2_ASAP7_75t_$suffix
source /syn/common/constraints/synthesis.sdc
puts "ASAP7 $vt $corner ($pvt); nominal FakeRAM timing proxies, ideal clock and zero wire parasitics"
report_checks -path_delay max -group_path_count 6 -fields {slew capacitance fanout} -digits 3
report_worst_slack -max -digits 3
set slack [sta::worst_slack -max]
if {![string is double -strict $slack] || abs($slack) > 1e12} {
  error "No finite setup timing result"
}
set setup_period [expr {$period - $slack}]
set memory_file [open /out/lib/sram_min_period_ps.txt]
set memory_period [string trim [read $memory_file]]
close $memory_file
set minimum_period [expr {max($setup_period, $memory_period)}]
puts [format "period_min = %.3f ps (setup %.3f ps, SRAM minimum %.3f ps)" $minimum_period $setup_period $memory_period]
puts [format "fmax = %.3f MHz" [expr {1e6 / $minimum_period}]]
