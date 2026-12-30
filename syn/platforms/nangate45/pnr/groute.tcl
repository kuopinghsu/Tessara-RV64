# step 5: global routing, without timing: router and timing data together do not fit into the memory      -> groute.odb
source /syn/setup.tcl
# a2, a3, a4: share of the wiring that stays free, see setup.tcl
# ci: most passes of the router, it stops earlier when no wire is left over; from pins: go on after the pin access
# only pins: stop after the pin access.  The router starts better in a process of its own: 2.4 GB less
array set opt {ci 40 from limits only {} a2 0.8 a3 0.5 a4 0.25}; array set opt $::env(OPTS)
proc mem {} { set f [open /proc/self/status]; set s [read $f]; close $f; regexp {VmRSS:\s+(\d+)} $s - r; regexp {VmSwap:\s+(\d+)} $s - w; return [format "%.1f GB" [expr {($r + $w) / 1048576.0}]] }
read_db $O/$opt(from).odb; say "read, [mem]"; set_thread_count $::env(THREADS)
if {$opt(from) ne "pins"} {
  # the clock tree generator asks for wide spacing on some trunks; the router would drop it net by net and start over
  set k 0; foreach w [[ord::get_db_block] getNets] { if {[$w getNonDefaultRule] ne "NULL"} { $w setNonDefaultRule NULL; incr k } }
  say "wide spacing removed from $k nets"
  pin_access; say "pins reachable, [mem]"; write_db $O/pins.odb; if {$opt(only) eq "pins"} exit }
wiring $opt(a2) $opt(a3) $opt(a4)
global_route -guide_file $O/route.guide -congestion_iterations $opt(ci) -congestion_report_file $O/congestion.rpt -congestion_report_iter_step 5 -allow_congestion -verbose
write_db $O/groute.odb; say "routed, [mem]"
exit
