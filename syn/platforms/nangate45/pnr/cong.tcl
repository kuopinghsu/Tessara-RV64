# not a step of the flow: quick estimate of the routing congestion of a placement      or.sh cong.tcl dir, OPTS="db place_r.odb"
source /syn/setup.tcl                            ;# without timing, to save memory
array set opt {db place_r.odb it 2 a2 0.8 a3 0.5 a4 0.25}; array set opt $::env(OPTS)
read_db $O/$opt(db); set_thread_count $::env(THREADS)
set_global_routing_layer_adjustment metal2 $opt(a2)
set_global_routing_layer_adjustment metal3 $opt(a3)
set_global_routing_layer_adjustment metal4-metal10 $opt(a4)
set_routing_layers -signal metal2-metal10 -clock metal4-metal10
set_macro_extension 2
global_route -congestion_iterations $opt(it) -congestion_report_file $O/cong.rpt -allow_congestion -verbose -skip_large_fanout_nets 2000
say "global routing done"
exit
