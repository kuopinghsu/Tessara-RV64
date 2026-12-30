# not a step of the flow: power of the cells and wires with the switching activity of a program
#   started by power.py, which translates the names of the activity and adds the memories; OPTS="db limits.odb act activity.txt"
# The library of the memories has no power data: power.py takes their energy per access from syn/memory/openram/lib/energy.txt.
source /syn/setup.tcl
array set opt {db limits.odb act activity.txt}; array set opt $::env(OPTS)
load_db $O/$opt(db); real_clock; estimate_parasitics -placement
set f [open $O/$opt(act)]; set len [lindex [gets $f] 1]
while {[gets $f l] >= 0} { if {[llength [split $l " "]] == 4} { lassign [split $l " "] t h i p; set act([string map {\\ {}} $i]\ $p) [list $t $h] } }
close $f; set n 0; set all 0
foreach i [[ord::get_db_block] getInsts] {
  set c [string map {\\ {}} [$i getName]]
  foreach t [$i getITerms] {
    if {![$t isOutputSignal]} continue
    set p [[$t getMTerm] getName]; incr all; if {![info exists act($c\ $p)]} continue
    lassign $act($c\ $p) k h; set pin [get_pins "[$i getName]/$p"]; if {$pin eq ""} continue
    set_power_activity -pins $pin -activity [expr {double($k) / $len}] -duty [expr {double($h) / $len}]; incr n } }
set_power_activity -input_ports [get_ports rst_n] -activity 0 -duty 1
say "activity of $n of $all outputs, the others follow from their inputs"
report_power -digits 4
report_activity_annotation
say "power done"
exit
