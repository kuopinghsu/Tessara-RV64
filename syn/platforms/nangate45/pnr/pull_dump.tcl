# first part of step pull: positions, connections and slacks of the cells for pull.py      -> pull_cells.txt, pull_nets.txt
# ideal 1: clock without the delays of the tree, for a placement before step cts
source /syn/setup.tcl
array set opt {pull cts ideal 0}; array set opt $::env(OPTS)
load_db $O/$opt(pull).odb; if {!$opt(ideal)} { real_clock }; estimate_parasitics -placement; timing "before pulling"
set b [ord::get_db_block]
set f [open $O/pull_cells.txt w]
foreach i [$b getInsts] { set x [$i getBBox]; set m [$i getMaster]
  puts $f "[$i getName] [$m getName] [expr {([$x xMin]+[$x xMax])/2}] [expr {([$x yMin]+[$x yMax])/2}] [string equal [$m getType] BLOCK]" }
close $f; say "cells"
# per net: driver, then every load with its slack in ps; clock, reset and constant nets are left out
set f [open $O/pull_nets.txt w]
foreach w [$b getNets] {
  if {[$w getSigType] ne "SIGNAL"} continue
  set l {}; set c "-"
  if {[$w getITermCount] > 200} continue
  foreach t [$w getITerms] {
    set i [$t getInst]
    if {[$t isOutputSignal]} { set c [$i getName]; continue }
    set s 9999; catch { set s [expr {round([get_property [get_pins [$i getName]/[[$t getMTerm] getName]] slack_max] * 1000)}] }
    lappend l "[$i getName]:$s" }
  foreach t [$w getBTerms] { set x [$t getBBox]; lappend l "@[$x xMin],[$x yMin]" }
  puts $f "$c $l" }
close $f; say "nets"
exit
