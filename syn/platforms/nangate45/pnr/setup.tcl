# common to all steps: libraries, wire model, helper procedures
set P /pdk; set O /o
source /syn/core.tcl
proc libs {} { global P
  read_liberty $P/lib/NangateOpenCellLibrary_typical.lib; read_liberty /sram/lvram.lib }
proc lefs {} { global P
  read_lef $P/lef/NangateOpenCellLibrary.tech.lef; read_lef $P/lef/NangateOpenCellLibrary.macro.mod.lef; read_lef /sram/lvram.lef }
proc rules {} { global P
  read_sdc /syn/chip.sdc; source $P/setRC.tcl
  # the last line: cells whose own layout breaks a design rule (METAL1.5, CONTACT.4, CONTACT.5)
  set_dont_use {TAPCELL_X1 FILLCELL_X1 AOI211_X1 OAI211_X1 CLKBUF_* ANTENNA_X1
    OAI221_X4 SDFF_X1 SDFFRS_X1 SDFFRS_X2 CLKGATE_X1 CLKGATE_X2 CLKGATETST_X8}
  set_thread_count $::env(THREADS) }
# the synthesis may use OAI221_X4; the setup repair makes up for the weaker cell
proc clean_cells {} { set n 0; set m [[ord::get_db] findMaster OAI221_X2]
  foreach i [[ord::get_db_block] getInsts] { if {[[$i getMaster] getName] eq "OAI221_X4"} { $i swapMaster $m; incr n } }
  puts "$n cells OAI221_X4 replaced" }
proc load_db {f} { libs; read_db $f; rules }
# after clock tree synthesis: real clock delays inside, their average for the bus outside
proc real_clock {} { global O
  set_propagated_clock [get_clocks clk]
  if {[file exists $O/latency.txt]} { set f [open $O/latency.txt]; set_clock_latency [string trim [read $f]] [get_clocks bus]; close $f } }
# share of the wiring left free.  a2, a3, a4: metal2, metal3 and the layers above.  The platform keeps 0.7 of metal3; the register
# file, routed alone, came out as well with 0.5, but not with 0.35 (and 0.7, 0.15 for the others).  The placement uses the same
# numbers: without them it takes all tracks for free and packs the cells too close to route
proc wiring {a2 a3 a4} {
  set_global_routing_layer_adjustment metal2 $a2; set_global_routing_layer_adjustment metal3 $a3
  set_global_routing_layer_adjustment metal4-metal10 $a4
  set_routing_layers -signal metal2-metal10 -clock metal4-metal10; set_macro_extension 2 }
proc say {s} { puts "\[[clock format [clock seconds] -format %H:%M:%S]\] $s"; flush stdout }
proc timing {s} { say "$s: worst slack [format %.3f [expr {[sta::worst_slack_cmd max] * 1e9}]] ns, total [format %.1f [expr {[sta::total_negative_slack_cmd max] * 1e9}]] ns" }
# worst paths grouped by the register (or memory pin) at their end
proc net_of {pin} { # RTL name of the register behind a pin
  set f [get_full_name $pin]; set i [[ord::get_db_block] findInst [file dirname $f]]
  if {$i ne "NULL"} { foreach n {Q QN} { set t [$i findITerm $n]; if {$t ne "NULL"} { set w [$t getNet]; if {$w ne "NULL"} { return [string map {\\ {}} [$w getName]] } } } }
  return [string map {\\ {}} $f] }
proc groups {n} {
  array unset G; set k 0
  foreach pe [find_timing_paths -path_delay max -group_path_count $n -endpoint_path_count 1] {
    set e [get_property $pe endpoint]; set s [get_property $pe startpoint]; set sl [get_property $pe slack]
    set g [regsub -all {\[\d+\]} [net_of $e] {}]
    if {![info exists G($g)]} { set G($g) [list $sl 0 [net_of $s]]; lappend order $g }
    lset G($g) 1 [expr {[lindex $G($g) 1] + 1}] }
  puts "worst slack, end points and first start point of each register group"
  foreach g $order { puts [format "  %7.3f %5d  %-44s <- %s" [lindex $G($g) 0] [lindex $G($g) 1] $g [lindex $G($g) 2]] } }
# legal places.  A cell between two memories may be far from the next free place: search 285 um and 420 um around it
rename detailed_placement detailed_placement_default
proc detailed_placement {} { detailed_placement_default -max_displacement {1500 300} }
