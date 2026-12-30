# The clock tree generator builds one tree for the memories and one for the registers and hardly aligns them: the
# memories get the clock 0.1 to 0.3 ns early, each at another time.  Buffers at the clock pin of every memory delay it to
# the average of the registers (plus 'late').  A memory whose data are later than its address gets the clock a little
# earlier, and the other way round ('lean' of the step before, with an ideal clock).
proc clock_pins {} {                               ;# name of the memory, its clock pins
  set l {}
  foreach i [[ord::get_db_block] getInsts] { set c [$i getMaster]
    if {[$c isBlock]} { foreach p {clk0 clk1} { if {[$c findMTerm $p] ne "NULL"} { lappend l [list $i $p] } } } }
  return $l }
proc lean {max} {                                  ;# half of the difference in slack, data minus address, for each memory
  foreach i [[ord::get_db_block] getInsts] { if {![[$i getMaster] isBlock]} continue
    set in 9; set out 9
    foreach t [$i getITerms] { set m [[$t getMTerm] getName]
      if {[$t getNet] eq "NULL" || [string match clk* $m] || [[$t getMTerm] getSigType] ne "SIGNAL"} continue
      set v [get_property [get_pins "[$i getName]/$m"] slack_max]; if {![string is double -strict $v]} continue
      if {[$t isOutputSignal]} { if {$v < $out} { set out $v } } else { if {$v < $in} { set in $v } } }
    set d [expr {($out - $in) / 2.0}]; if {$d > $max} { set d $max }; if {$d < -$max} { set d -$max }
    set ::lean([$i getName]) $d
    puts [format "%-26s slack of the address %6.3f, of the data %6.3f: clock %+.3f ns" [string map {\\ {}} [$i getName]] $in $out $d] } }
proc latencies {} {                                ;# average and extremes of the clock arrival: memories, registers
  foreach k {m r} { set n($k) 0; set s($k) 0.0; set lo($k) 1e9; set hi($k) 0 }
  foreach i [[ord::get_db_block] getInsts] {
    set c [$i getMaster]
    if {[$c isBlock]} { set k m; set p [expr {[$c findMTerm clk1] eq "NULL" ? "clk0" : "clk1"}] } elseif {[string match DFF* [$c getName]]} { set k r; set p CK } else continue
    if {$k eq "r" && [incr skip] % 20} continue
    set a [get_property [get_pins "[$i getName]/$p"] arrival_max_rise]
    if {![string is double -strict $a]} continue
    incr n($k); set s($k) [expr {$s($k) + $a}]; if {$a < $lo($k)} { set lo($k) $a }; if {$a > $hi($k)} { set hi($k) $a } }
  foreach k {m r} { lappend o [expr {$s($k) / $n($k)}] $lo($k) $hi($k) }
  say [format "clock arrival: memories %.3f (%.3f to %.3f), registers %.3f (%.3f to %.3f) ns" {*}$o]
  return [list [lindex $o 0] [lindex $o 3]] }
proc balance {late} {
  lassign [latencies] m r; set u [[ord::get_db_block] getDbUnitsPerMicron]; set id 0
  for {set k 0} {$k < 20} {incr k} {
    set n 0
    foreach ip [clock_pins] { lassign $ip i p; set pin [get_pins "[$i getName]/$p"]
      set need [expr {$r + $late + ([info exists ::lean([$i getName])] ? $::lean([$i getName]) : 0) - [get_property $pin arrival_max_rise]}]
      if {$need < 0.014} continue
      lassign [[$i findITerm $p] getAvgXY] ok x y
      for {set j 0} {$j < max(1, int($need / 0.035))} {incr j} {     ;# 0.025 to 0.03 ns per buffer
        insert_buffer -buffer_cell BUF_X8 -location [list [expr {$x / $u}] [expr {$y / $u}]] -load_pins $pin -buffer_name clkdly_$id -net_name clkdly_n_$id
        incr id; incr n } }
    if {!$n} break
    detailed_placement; estimate_parasitics -placement; say "clock delayed by $n buffers"; latencies }
  foreach ip [clock_pins] { lassign $ip i p; puts [format "%-26s %s  %.3f ns" [string map {\\ {}} [$i getName]] $p [get_property [get_pins "[$i getName]/$p"] arrival_max_rise]] } }
