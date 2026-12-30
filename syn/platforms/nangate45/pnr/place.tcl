# step 2: placement and the reset tree                                                    -> place_r.odb
# arr 1: flip-flops of the register files as arrays, see array.tcl; irf, frf: x y dx dy
# cap 1: registers behind the instruction cache at the data pins of the memories
# rb 1: without the buffers of the synthesis, which join cells that need not stand together; the next step
#       adds new ones, which takes hours
# rt 1: cells move apart where the wires would not fit, by a quick estimate; 2: as the global router finds it
# a2, a3, a4: share of the wiring that stays free, as in groute.tcl.  With more than 0 the cells move apart everywhere, which costs a third
#             more wire and the 600 MHz
# pad: empty sites left and right of every cell during the placement; more room for the wires of small cells with many pins
# phi: how fast the weight of the density may grow, 1.05 in OpenROAD.  Smaller steps, 1.02 to 1.04, because the placement can run away: the
#      wires (HPWL) grow to several times their length at an overflow of about 0.2
# td 0: shortest wires; the setup repair of the next step has been enough
# td 1, 2: timing-driven, with buffers that are thrown away (1) or kept (2); more than an hour longer
source /syn/setup.tcl; source /syn/array.tcl
proc spread {file} { set f [open $file]; set k 0; set u [[ord::get_db_block] getDbUnitsPerMicron]
  while {[gets $f l] >= 0} { lassign $l x1 y1 x2 y2 d
    set x [odb::dbBlockage_create [ord::get_db_block] {*}[lmap v [list $x1 $y1 $x2 $y2] {expr {int($v * $u)}}]]; $x setMaxDensity $d; incr k }
  close $f; puts "$k areas with a lower cell density" }
array set opt {density 0.75 td 0 rt 0 rb 0 arr 1 cap 1 a2 0 a3 0 a4 0 pad {0 0} phi 1.03 from floorplan spread {}}
set opt(irf) $core(irf); set opt(frf) $core(frf); array set opt $::env(OPTS)
load_db $O/$opt(from).odb
set_dont_touch [get_nets rst_n]
if {$opt(rb)} { remove_buffers; report_design_area }
if {$opt(arr)} { place_array u_core.u_irf. {*}$opt(irf) $core(nirf); place_array u_core.u_frf. {*}$opt(frf) $core(nfrf) }
if {$opt(cap)} { place_behind {^g_icw\[\d\]\.g_b\[\d\]\.u_ic_dat$} 4.2 $core(icq) }
set args [list -density $opt(density) -pad_left [lindex $opt(pad) 0] -pad_right [lindex $opt(pad) 1]]
if {$opt(rt)} { lappend args -routability_driven; wiring $opt(a2) $opt(a3) $opt(a4); if {$opt(rt) == 2} { lappend args -routability_use_grt } }
if {$opt(phi) ne ""} { lappend args -max_phi_coef $opt(phi) }
if {$opt(td) == 1} { lappend args -timing_driven -keep_resize_below_overflow 0 }
if {$opt(td) == 2} { lappend args -timing_driven }
if {$opt(from) ne "floorplan"} { lappend args -skip_initial_place }
if {$opt(spread) ne ""} { spread $O/$opt(spread) }
global_placement {*}$args
foreach x [[ord::get_db_block] getBlockages] { if {[$x getMaxDensity] > 0} { odb::dbBlockage_destroy $x } }
if {$opt(arr) || $opt(cap)} { free_arrays }                       ;# from here on they may move a little
estimate_parasitics -placement; timing "placed"
write_db $O/place_g.odb
# one pin cannot drive 17000 flip-flops: the reset gets a tree like a clock
unset_dont_touch [get_nets rst_n]
clock_tree_synthesis -clk_nets rst_n -dont_use_dummy_load -buf_list {BUF_X8 BUF_X16} -root_buf BUF_X16 -sink_clustering_enable -sink_clustering_size 40 -sink_clustering_max_diameter 80
detailed_placement; say "reset tree"
write_db $O/place_r.odb                            ;# the timing of this session is stale now: go on from the file
exit
