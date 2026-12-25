# second half of step 5: timing with the wire lengths and layers planned by the global router
source /syn/setup.tcl
load_db $O/groute.odb
real_clock
estimate_parasitics -global_routing; timing "global routing"
say "hold: worst slack [format %.3f [expr {[sta::worst_slack_cmd min] * 1e9}]] ns"
report_wire_length -net * -global_route -file $O/wires.csv
report_check_types -max_slew -max_capacitance -violators -format end
groups 8000
exit
