# step limits: earlier clock for memories with late data, moves the last late cells behind memory outputs, repairs outputs with
# too much load or too flat edges                                                                             -> limits.odb
# moves: most rounds of the first part; limits.log ends with the check of all limits
source /syn/setup.tcl
array set opt {from pull moves 6}; array set opt $::env(OPTS)
proc ws {} { return [expr {[sta::worst_slack_cmd max] * 1e9}] }
proc hs {} { return [expr {[sta::worst_slack_cmd min] * 1e9}] }
proc mid {o} { set r [$o getBBox]; return [list [expr {([$r xMin] + [$r xMax]) / 2}] [expr {([$r yMin] + [$r yMax]) / 2}]] }
proc legal {} { detailed_placement; check_placement; estimate_parasitics -placement; timing "legal" }
load_db $O/$opt(from).odb; real_clock; estimate_parasitics -placement; timing "start"
set b [ord::get_db_block]; set best [ws]; write_db $O/limits.odb

# cts gave every memory the clock of the average register.  Where the data are late now and the address has time to spare, the
# clock comes earlier again: without the last delay buffer in front of its pin (balance.tcl), 0.03 ns each, up to three times.
proc spare {i} { set in 9; set out 9                                          ;# slack of the inputs and of the data of a memory
  foreach t [$i getITerms] { set m [[$t getMTerm] getName]
    if {[$t getNet] eq "NULL" || [string match clk* $m] || [[$t getMTerm] getSigType] ne "SIGNAL"} continue
    set v [get_property [get_pins "[$i getName]/$m"] slack_max]; if {![string is double -strict $v]} continue
    if {[$t isOutputSignal]} { if {$v < $out} { set out $v } } else { if {$v < $in} { set in $v } } }
  return [list $in $out] }
proc earlier {} { set n 0
  foreach i [[ord::get_db_block] getInsts] { if {![[$i getMaster] isBlock]} continue
    lassign [spare $i] in out; if {$out >= 0.015 || $in - $out < 0.06} continue
    set t [$i findITerm [expr {[[$i getMaster] findMTerm clk1] eq "NULL" ? "clk0" : "clk1"}]]; set net [$t getNet]    ;# clock of the read port
    set d [$net getFirstOutput]; if {$d eq "NULL"} continue
    set f [$d getInst]; if {![string match clkdly_* [$f getName]] || [llength [$net getITerms]] != 2} continue
    say "[$i getName]: slack of the address [format %.3f $in], of the data [format %.3f $out]: clock without [$f getName]"
    set src [[$f findITerm A] getNet]; $t disconnect; $t connect $src; odb::dbInst_destroy $f; odb::dbNet_destroy $net; incr n }
  return $n }
for {set k 1} {$k <= 3 && [earlier] > 0} {incr k} { legal; if {[ws] > $best - 0.001} { set best [ws]; write_db $O/limits.odb } }

# A register behind a memory often stands next to the gates it feeds, far from the memory.  The setup repair changes sizes and
# buffers but moves nothing.  Here the register and the gates between go half of the way (0.8 in every second round) to the memory.
for {set k 1} {$k <= $opt(moves) && $best < 0.0} {incr k} {
  set pe ""; foreach p [find_timing_paths -path_delay max -group_path_count 1] {        ;# one path for each clock
    if {$pe eq "" || [get_property $p slack] < [get_property $pe slack]} { set pe $p } }
  set ff [$b findInst [file dirname [get_full_name [get_property $pe endpoint]]]]; set pin ""; set chain {}
  if {$ff ne "NULL" && [string match *DFF* [[$ff getMaster] getName]]} {
    set net [[$ff findITerm D] getNet]; set chain [list $ff]
    while {[llength $chain] <= 4} {                                                      ;# back from the register to the memory
      set d [$net getFirstOutput]; if {$d eq "NULL"} { break }
      set i [$d getInst]; if {[[$i getMaster] isBlock]} { set pin $d; break }
      if {[string match *DFF* [[$i getMaster] getName]]} { break }
      lappend chain $i; set net ""
      foreach t [$i getITerms] { if {![$t isInputSignal] || [$t getNet] eq "NULL"} { continue }
        set o [[$t getNet] getFirstOutput]; if {$o eq "NULL"} { continue }
        if {$net eq "" || [[[$o getInst] getMaster] isBlock]} { set net [$t getNet] } }
      if {$net eq ""} { break } } }
  if {$pin eq ""} { say "the worst path does not come from a memory over at most 4 gates: nothing moved"; break }
  lassign [mid $pin] px py; set f [expr {$k % 2 ? 0.5 : 0.8}]
  foreach i $chain { lassign [mid $i] x y; set m [$i getMaster]
    say "[$i getName] ([$m getName]), [expr {(abs($x - $px) + abs($y - $py)) / 2000}] um from [[$pin getInst] getName], moves by $f of the way"
    $i setLocation [expr {int($x + $f * ($px - $x)) - [$m getWidth] / 2}] [expr {int($y + $f * ($py - $y)) - [$m getHeight] / 2}] }
  legal; if {[ws] > $best} { set best [ws]; write_db $O/limits.odb } }
if {[ws] < $best} { say "the best state was an earlier one: start again from limits.odb with moves 0"; exit 1 }

# load, slope and fanout of all outputs
proc over {} { global O; report_check_types -max_slew -max_capacitance -max_fanout -violators > $O/limits.txt
  set f [open $O/limits.txt]; set n 0; while {[gets $f l] >= 0} { if {[string match *VIOLATED* $l]} { incr n } }; close $f; return $n }
say "[over] outputs over a limit"
for {set k 1} {$k <= 3 && [over] > 0} {incr k} {
  repair_design -verbose
  estimate_parasitics -placement
  if {[ws] < 0.0} { repair_timing -setup -setup_margin 0.003 -repair_tns 100 -skip_last_gasp }
  repair_timing -hold -hold_margin 0.03 -allow_setup_violations; legal }
write_db $O/limits.odb; write_verilog $O/chip.v               ;# the netlist for compare.sh
timing "step finished"; say "hold: worst slack [format %.3f [hs]] ns"
say "[over] outputs over a limit of load, slope or fanout"
set n 0; foreach p [find_timing_paths -path_delay max -group_path_count 100000 -slack_max 0.0] { incr n }; say "$n end points late"
report_check_types -min_pulse_width -violators
report_design_area; exit
