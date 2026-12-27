# second half of step pull: moves the late gates (pull.py), legal places, setup and hold repair       -> pull.odb
# ideal 1: clock without the delays of the tree; repair 0: only move, and write the result to the file named by save
source /syn/setup.tcl
array set opt {pull cts margin 0.05 tns 100 repair 1 moves pull_moves.txt ideal 0 save {}}; array set opt $::env(OPTS)
load_db $O/$opt(pull).odb; if {!$opt(ideal)} { real_clock }
set b [ord::get_db_block]; set k 0; set f [open $O/$opt(moves)]
while {[gets $f l] >= 0} { lassign $l n x y; set i [$b findInst $n]; if {$i eq "NULL"} { error "no cell $n" }
  set m [$i getMaster]; $i setLocation [expr {int($x - [$m getWidth]/2)}] [expr {int($y - [$m getHeight]/2)}]; incr k }
close $f; say "$k gates moved"
estimate_parasitics -placement; timing "before legalization"
detailed_placement; estimate_parasitics -placement; timing "legal"
if {$opt(repair)} {
  repair_timing -setup -setup_margin $opt(margin) -repair_tns $opt(tns) -skip_last_gasp -verbose; timing "setup repaired"
  repair_timing -hold -hold_margin 0.03 -allow_setup_violations; timing "hold repaired"
  detailed_placement; check_placement             ;# no improve_placement: it shortens wires without looking at the timing
  estimate_parasitics -placement; timing "step finished"
  say "hold: worst slack [format %.3f [expr {[sta::worst_slack_cmd min] * 1e9}]] ns"
  report_design_area; groups 8000; write_db $O/pull.odb
} elseif {$opt(save) ne ""} { write_db $O/$opt(save).odb }
exit
