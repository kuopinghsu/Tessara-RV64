# step 4: clock balance, setup and hold repair with the real clock                          -> cts_g.odb, cts.odb
# late: clock arrival at the memories after the average register, ns; from g: go on from cts_g.odb (then without lean)
# lean: most that one memory may get the clock earlier or later than the average, ns
source /syn/setup.tcl
source /syn/balance.tcl
array set opt {tns 100 margin 0.05 hold 1 late 0 lean 0.10 from place}; array set opt $::env(OPTS)
if {$opt(from) ne "g"} {
  load_db $O/place.odb
  estimate_parasitics -placement; timing "ideal clock"
  lean $opt(lean)
  set_propagated_clock [get_clocks clk]
  estimate_parasitics -placement; repair_clock_nets
  detailed_placement; estimate_parasitics -placement
  write_db $O/cts_g.odb
} else { load_db $O/cts_g.odb; set_propagated_clock [get_clocks clk]; estimate_parasitics -placement }
balance $opt(late)
detailed_placement; estimate_parasitics -placement
set f [open $O/latency.txt w]; puts $f [format %.4f [lindex [latencies] 1]]; close $f
real_clock; timing "clock tree"; report_clock_skew
repair_timing -setup -setup_margin $opt(margin) -repair_tns $opt(tns) -skip_last_gasp -verbose; timing "setup repaired"
if {$opt(hold)} { repair_timing -hold -hold_margin 0.03 -allow_setup_violations; timing "hold repaired" }
detailed_placement; check_placement
estimate_parasitics -placement; timing "step finished"
say "hold: worst slack [format %.3f [expr {[sta::worst_slack_cmd min] * 1e9}]] ns"
report_design_area; groups 8000
write_db $O/cts.odb
exit
