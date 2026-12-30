read_liberty /cells.lib
read_liberty /sram.lib
read_db /route/route.odb
read_sdc /route/chip.sdc
read_spef /route/chip.spef
if {[llength [all_clocks]] == 0} {
  error "No clock constraints read from the routed design SDC"
}
set_propagated_clock [all_clocks]
set_cmd_units -time ps -capacitance fF
puts "Post-route $::env(PLATFORM), standard-cell corner $::env(CORNER), SRAM corner $::env(MEMORY_CORNER)"
report_clock_properties [all_clocks]
report_parasitic_annotation

foreach {mode label} {max Setup min Hold} {
  set slack [sta::worst_slack -$mode]
  if {![string is double -strict $slack] || abs($slack) > 1e12} {
    error "No finite $label timing result"
  }
  puts [format "%s worst slack = %.3f ps" $label $slack]
  report_tns -$mode -digits 3
  report_checks -path_delay $mode -group_path_count 3 -fields {slew cap fanout} -digits 3
}
source /syn/common/reports/activity.tcl
report_design_area
set block [ord::get_db_block]
set unit [$block getDbUnitsPerMicron]
set die [$block getDieArea]
set die_area [expr {double([$die xMax] - [$die xMin]) * ([$die yMax] - [$die yMin]) / $unit**2}]
set macro_area 0.0
foreach inst [$block getInsts] {
  set master [$inst getMaster]
  if {[$master isBlock]} {
    set macro_area [expr {$macro_area + double([$master getWidth]) * [$master getHeight] / $unit**2}]
  }
}
puts [format "Die area = %.3f um^2" $die_area]
puts [format "Macro area = %.3f um^2" $macro_area]
