# step 3: clock tree, buffers for long wires and heavy loads, setup repair with an ideal clock -> place_d.odb, place.odb
# The tree comes first: with all 75000 clock pins on one net, every change of a flip-flop makes the timing analysis look
# at all of them again, and the repair takes hours.  Its real delays count from the next step on.
# rd 1: repair_design, about 20 minutes on one thread; from d: go on after it from place_d.odb; to d: end there, with the late groups
# wns 1: worst paths first; only for a placement with the buffers of the synthesis
# margin: setup slack to aim for in ns; the clock tree and the routed wires will take some of it
source /syn/setup.tcl
array set opt {tns 100 rd 1 wns 0 from r to place margin 0.06}; array set opt $::env(OPTS)
if {$opt(from) eq "r"} {
  load_db $O/place_r.odb
  # a tie cell next to every constant pin; first, or repair_design spends hours on buffers for a net of 11000 pins
  repair_tie_fanout -separation 5 LOGIC0_X1/Z; repair_tie_fanout -separation 5 LOGIC1_X1/Z; say "constants"
  repair_clock_inverters
  clock_tree_synthesis -buf_list {BUF_X4 BUF_X8 BUF_X16} -root_buf BUF_X16 -sink_clustering_enable
  unset_propagated_clock [get_clocks clk]          ;# set by clock_tree_synthesis, but the bus has no real clock yet
  report_cts; detailed_placement; say "clock tree"
  estimate_parasitics -placement; timing "placed"
  if {$opt(wns)} { repair_timing -setup -repair_tns 0 -skip_last_gasp; timing "worst paths repaired" }
  if {$opt(rd)} { repair_design -slew_margin 10 -cap_margin 10 -verbose; timing "wires buffered" }
  detailed_placement; improve_placement              ;# shorter wires; before the repair, because it does not look at the timing
  write_db $O/place_d.odb
} else { load_db $O/place_d.odb }
estimate_parasitics -placement; timing "legal"
if {$opt(to) eq "d"} { groups 8000; exit }
repair_timing -setup -setup_margin $opt(margin) -repair_tns $opt(tns) -skip_last_gasp -verbose; timing "setup repaired"
detailed_placement; check_placement
estimate_parasitics -placement; timing "step finished"
report_check_types -max_slew -max_capacitance -violators -format end
report_design_area; groups 8000
write_db $O/place.odb
exit
