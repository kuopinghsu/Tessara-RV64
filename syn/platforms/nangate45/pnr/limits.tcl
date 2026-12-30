# step limits: earlier clock for memories with late data, later clock for late registers with time to spare behind them, moves the last
# late cells behind memory outputs, repairs outputs with too much load or too flat edges                       -> limits.odb
# moves: most rounds of the first part; margin: slack in ns that these rounds aim at; limits.log ends with the check of all limits
# early 0: no earlier clock for memories; round: rounds of the last part done so far.  Exit status 3: pnr.sh starts the script
# again, from limits.odb with moves 0 and this round, and with early 0 if the last changes had made it worse
source /syn/setup.tcl
array set opt {from pull moves 6 margin 0.02 early 1 round 0}; array set opt $::env(OPTS)
proc again {why} { say "$why: start again from limits.odb"; exit 3 }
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
for {set k 1} {$k <= 3 && $opt(early) && [earlier] > 0} {incr k} { legal; if {[ws] > $best - 0.001} { set best [ws]; write_db $O/limits.odb } }

# A register behind a memory often stands next to the gates it feeds, far from the memory.  The setup repair changes sizes and
# buffers but moves nothing.  Here the registers and the gates between go half of the way (0.8 in every second round) to the memory:
# in each round all that are late, because the bits of one word stand side by side and the next bit is as late as the worst.
proc behind_mem {ff} {                                               ;# {output of the memory, register and gates}, or {} if there is none
  if {$ff eq "NULL" || ![string match *DFF* [[$ff getMaster] getName]]} { return {} }
  set net [[$ff findITerm D] getNet]; set chain [list $ff]
  while {[llength $chain] <= 4} {                                                        ;# back from the register to the memory
    set d [$net getFirstOutput]; if {$d eq "NULL"} { return {} }
    set i [$d getInst]; if {[[$i getMaster] isBlock]} { return [list $d $chain] }
    if {[string match *DFF* [[$i getMaster] getName]]} { return {} }
    lappend chain $i; set net ""
    foreach t [$i getITerms] { if {![$t isInputSignal] || [$t getNet] eq "NULL"} { continue }
      set o [[$t getNet] getFirstOutput]; if {$o eq "NULL"} { continue }
      if {$net eq "" || [[[$o getInst] getMaster] isBlock]} { set net [$t getNet] } }
    if {$net eq ""} { return {} } }
  return {} }

# Other late registers get the clock later, about 0.018 ns for each buffer, if the paths behind them have that time to spare and no data come too early.
proc slack {t w} { set v [get_property [get_pins "[[$t getInst] getName]/[[$t getMTerm] getName]"] $w]; return [expr {[string is double -strict $v] ? $v : 9}] }
proc later {margin} { global b clkl; set n 0; set u [$b getDbUnitsPerMicron]
  set late {}; foreach p [find_timing_paths -path_delay max -group_path_count 500 -slack_max $margin] {       ;# first all of them: a new buffer ends the paths
    lappend late [get_property $p slack] [file dirname [get_full_name [get_property $p endpoint]]] }
  foreach {d name} $late { set i [$b findInst $name]
    if {$i eq "NULL" || ![string match *DFF* [[$i getMaster] getName]] || [behind_mem $i] ne {}} continue
    set h [slack [$i findITerm D] slack_min]; set q 9
    foreach o {Q QN} { set t [$i findITerm $o]; if {$t ne "NULL" && [$t getNet] ne "NULL"} { set v [slack $t slack_max]; if {$v < $q} { set q $v } } }
    set c [expr {int(ceil(($margin - $d) / 0.018))}]; while {$c > 0 && ($q - 0.018 * $c < $margin || $h - 0.018 * $c < 0.03)} { incr c -1 }
    say "[$i getName]: slack [format %.3f $d], behind it [format %.3f $q], hold [format %.3f $h]: $c clock buffers"
    set ck [$i findITerm CK]; lassign [$ck getAvgXY] ok x y
    for {set j 0} {$j < $c} {incr j} { incr n
      insert_buffer -buffer_cell BUF_X4 -location [list [expr {$x / $u}] [expr {$y / $u}]] -load_pins [get_pins "[$i getName]/CK"] -buffer_name clklat_[incr clkl] -net_name clklat_n_$clkl } }
  return $n }
set clkl 0
for {set k 1} {$k <= 3 && $opt(moves) && $best < $opt(margin) && [later $opt(margin)] > 0} {incr k} {
  legal; if {[hs] < 0.03} { repair_timing -hold -hold_margin 0.03 -allow_setup_violations; legal }
  if {[ws] > $best} { set best [ws]; write_db $O/limits.odb } }

for {set k 1} {$k <= $opt(moves) && $best < $opt(margin)} {incr k} {
  set late {}; foreach p [find_timing_paths -path_delay max -group_path_count 2000 -slack_max $opt(margin)] {   ;# one path for each end point
    lappend late [list [get_property $p slack] [get_full_name [get_property $p endpoint]]] }
  set f [expr {$k % 2 ? 0.5 : 0.8}]; array unset moved; set n 0; set worst 1
  foreach l [lsort -real -index 0 $late] {
    lassign [behind_mem [$b findInst [file dirname [lindex $l 1]]]] pin chain
    if {$pin eq ""} { if {$worst} { break }; continue }
    set worst 0; incr n; lassign [mid $pin] px py
    foreach i $chain { if {[info exists moved([$i getName])]} { continue }
      set moved([$i getName]) 1; lassign [mid $i] x y; set m [$i getMaster]
      if {$n <= 3} { say "[$i getName] ([$m getName]), [expr {(abs($x - $px) + abs($y - $py)) / 2000}] um from [[$pin getInst] getName], moves by $f of the way" }
      $i setLocation [expr {int($x + $f * ($px - $x)) - [$m getWidth] / 2}] [expr {int($y + $f * ($py - $y)) - [$m getHeight] / 2}] } }
  if {$worst} { say "the worst path does not come from a memory over at most 4 gates: nothing moved"; break }
  say "$n of [llength $late] late registers moved, [array size moved] cells"
  legal; if {[ws] > $best} { set best [ws]; write_db $O/limits.odb } }
if {[ws] < $best} { again "the best state was an earlier one" }

# load, slope and fanout of all outputs
proc over {} { global O; report_check_types -max_slew -max_capacitance -max_fanout -violators > $O/limits.txt
  set f [open $O/limits.txt]; set n 0; while {[gets $f l] >= 0} { if {[string match *VIOLATED* $l]} { incr n } }; close $f; return $n }
say "[over] outputs over a limit"
# One round for each process: the setup repair removes buffers, and repair_design of the same process may still look for their pins
# and stop with ORD-2018 or signal 11 (OpenROAD of librelane 3.0.4)
if {$opt(round) < 3 && [over] > 0} {
  repair_design -verbose
  estimate_parasitics -placement
  if {[ws] < 0.0} { repair_timing -setup -setup_margin 0.003 -repair_tns 100 -skip_last_gasp }
  repair_timing -hold -hold_margin 0.03 -allow_setup_violations; legal
  if {$opt(round) < 2 && [over] > 0} { write_db $O/limits.odb; again "[over] outputs over a limit after round [expr {$opt(round) + 1}]" } }
write_db $O/limits.odb; write_verilog $O/chip.v               ;# the netlist for compare.sh
timing "step finished"; say "hold: worst slack [format %.3f [hs]] ns"
say "[over] outputs over a limit of load, slope or fanout"
set n 0; foreach p [find_timing_paths -path_delay max -group_path_count 100000 -slack_max 0.0] { incr n }; say "$n end points late"
report_check_types -min_pulse_width -violators > $O/pulses.txt; set f [open $O/pulses.txt]; set r [read $f]; close $f; puts $r
say "[regexp -all VIOLATED $r] clock pulses too short"
report_design_area; exit
