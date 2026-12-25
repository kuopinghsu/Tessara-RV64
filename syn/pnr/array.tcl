# Flip-flops of a register file as a regular array: one register per line, one bit per column.  The placer sees only
# nets, not the array in them, and needs two to three times the wire.  The gates between the flip-flops are left to it.
# pre: name of the register file ("u_core.u_irf"); x, y: lower left corner; dx, dy: pitch in um; regs: least number of registers
# gap: extra space between the tiles of 16 x 16 flip-flops (g_c[column].g_t[row] in rtl/lv_rf.sv), in um
proc place_array {pre x y dx dy regs {gap 0}} {
  set b [ord::get_db_block]; set r0 [lindex [$b getRows] 0]; set bb [$r0 getBBox]; set u [$b getDbUnitsPerMicron]
  set ox [$bb xMin]; set oy [$bb yMin]; set sw [[$r0 getSite] getWidth]; set sh [[$r0 getSite] getHeight]
  set n0 [$r0 getOrient]; set n 0; set l [string length $pre]
  foreach w [$b getNets] {
    set m [string map {\\ {}} [$w getName]]
    if {[string range $m 0 $l-1] ne $pre || ![regexp {g_c\[(\d+)\]\.g_t\[(\d+)\]\.(?:tq|u_t\.q|u_t\.g_r\[0\]\.u_r\.d)\[(\d+)\]$} $m -> c t k]} continue
    set f [$w getFirstOutput]; if {$f eq "NULL"} continue
    set f [$f getInst]; if {![string match DFF* [[$f getMaster] getName]]} continue
    set i [expr {$t * 16 + $k / 16}]; set j [expr {$c * 16 + $k % 16}]
    set row [expr {round((($y + $i * $dy + $t * $gap) * $u - $oy) / double($sh))}]
    $f setOrient [expr {$row % 2 ? ($n0 eq "R0" ? "MX" : "R0") : $n0}]
    $f setLocation [expr {$ox + round((($x + $j * $dx + $c * $gap) * $u - $ox) / double($sw)) * $sw}] [expr {$oy + $row * $sh}]
    $f setPlacementStatus FIRM; lappend ::array_cells $f; incr n
  }
  puts "$pre: $n flip-flops placed"; if {$n < $regs * 64} { puts "ERROR: expected [expr {$regs * 64}]"; exit 1 }
}
proc free_arrays {} { foreach f $::array_cells { $f setPlacementStatus PLACED } }
# Registers behind the data outputs of memories, right at the pins.  The data arrive late and leave no time for a long wire; the
# logic behind the registers has more.  The placer sees only the length of all wires and puts the registers next to the logic.
# pat: names of the memories; out: distance of the first row from the edge of the memory, um; cnt: expected registers
proc place_behind {pat out cnt} {
  set b [ord::get_db_block]; set r0 [lindex [$b getRows] 0]; set u [$b getDbUnitsPerMicron]; set n0 [$r0 getOrient]
  set ox [[$r0 getBBox] xMin]; set oy [[$r0 getBBox] yMin]; set sw [[$r0 getSite] getWidth]; set sh [[$r0 getSite] getHeight]; set n 0
  foreach i [$b getInsts] {
    if {![[$i getMaster] isBlock] || ![regexp $pat [string map {\\ {}} [$i getName]]]} continue
    set bb [$i getBBox]; set l {}; array unset end
    foreach t [$i getITerms] {
      if {![$t isOutputSignal] || [$t getNet] eq "NULL"} continue
      lassign [$t getAvgXY] ok x y; set todo [list [$t getNet]]
      while {[llength $todo]} {                    ;# through the multiplexer that holds the old value, and buffers
        set w [lindex $todo 0]; set todo [lrange $todo 1 end]
        foreach s [$w getITerms] { if {[$s isOutputSignal]} continue
          set c [$s getInst]; set m [[$c getMaster] getName]
          if {[string match DFF* $m]} { lappend l [list $x $y $c] } elseif {[regexp {^(BUF|INV|MUX2)_} $m]} { lappend todo [[$c getFirstOutput] getNet] } } } }
    foreach p [lsort -real -index 0 $l] {
      lassign $p x y c; set wd [[$c getMaster] getWidth]
      if {[$c getPlacementStatus] eq "FIRM"} continue
      set up [expr {$y > ([$bb yMin] + [$bb yMax]) / 2}]
      set row [expr {$up ? int(ceil(([$bb yMax] + $out * $u - $oy) / double($sh))) : int(floor(([$bb yMin] - $out * $u - $oy) / double($sh))) - 1}]
      set x0 [expr {$ox + round(($x - $wd / 2.0 - $ox) / double($sw)) * $sw}]
      while {[info exists end($row)] && $end($row) > $x0} { incr row [expr {$up ? 1 : -1}] }
      set end($row) [expr {$x0 + $wd}]
      $c setOrient [expr {$row % 2 ? ($n0 eq "R0" ? "MX" : "R0") : $n0}]; $c setLocation $x0 [expr {$oy + $row * $sh}]
      $c setPlacementStatus FIRM; lappend ::array_cells $c; incr n }
    puts "[string map {\\ {}} [$i getName]]: rows used [llength [array names end]]" }
  puts "$pat: $n registers placed at the memories"; if {$n != $cnt} { puts "ERROR: expected $cnt"; exit 1 } }
