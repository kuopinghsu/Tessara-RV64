# step 6: detailed routing, filler cells                                                 -> route.odb, route_drc.rpt
# No timing in this process: the router needs the memory.
set P /pdk; set O /o
array set opt {iter 40}; array set opt $::env(OPTS)
proc say {s} { puts "\[[clock format [clock seconds] -format %H:%M:%S]\] $s"; flush stdout }
read_db $O/groute.odb; set_thread_count $::env(THREADS)
detailed_route -output_drc $O/route_drc.rpt -output_maze $O/maze.log -droute_end_iter $opt(iter) -verbose 1
say "detailed routing finished"; write_db $O/route_d.odb
check_antennas -report_file $O/antenna.rpt
filler_placement {FILLCELL_X1 FILLCELL_X2 FILLCELL_X4 FILLCELL_X8 FILLCELL_X16 FILLCELL_X32}
global_connect; check_placement
write_db $O/route.odb; say "step finished"
exit
