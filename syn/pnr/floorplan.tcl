# step 1: die, memories, power grid, well taps, pins                                     -> floorplan.odb
source /syn/setup.tcl
libs; lefs; read_verilog $O/netlist.v; link_design lv_top; rules; clean_cells
timing "without wires"
# ways of the data cache: the netlist knows
set ways 0; foreach i [[ord::get_db_block] getInsts] { if {[regexp {^g_dcc\[0\]\.g_w\[\d+\]\.u_dc_dat$} [string map {\\ {}} [$i getName]]]} { incr ways } }
switch $ways { 4 { set h $core(h) } 8 { set h $core(h8) } default { puts "ERROR: no floorplan for a data cache with $ways ways"; exit 1 } }
array set opt [list w $core(w) h $h macros /syn/macros.tcl]; array set opt $::env(OPTS)
set W $opt(w); set H $opt(h)
initialize_floorplan -site FreePDK45_38x28_10R_NP_162NW_34O -die_area "0 0 $W $H" -core_area "10.07 11.2 [expr {$W - 10.07}] [expr {$H - 11.2}]"
source $P/tracks_1.2.0.info
# ---- memories
proc put {name x y o} { set x [expr {round($x / 0.19) * 0.19}]; set y [expr {round($y / 1.4) * 1.4}]
  place_macro -macro_name [string map {\[ \\\[ \] \\\]} $name] -location "$x $y" -orientation $o -exact }
set mems {}; foreach i [[ord::get_db_block] getInsts] { if {[[$i getMaster] isBlock]} { lappend mems [string map {\\ {}} [$i getName]] } }
proc has {name} { expr {[lsearch -exact $::mems $name] >= 0} }                 ;# is there such a memory?
source $opt(macros)
foreach i [[ord::get_db_block] getInsts] { if {[[$i getMaster] isBlock] && ![$i isPlaced]} {
  puts "ERROR: no place for the memory [$i getName]: macros.tcl is for the default sizes of the core"; exit 1 } }
tapcell -distance 120 -tapcell_master TAPCELL_X1 -endcap_master TAPCELL_X1 -halo_width_x 2 -halo_width_y 2.8
# ---- power: rails on metal1, straps on metal4 and metal7.  The memories have supply rings on metal3 and metal4 at their
# edges; straps on metal5 cross these, and metal6 joins them with metal7
add_global_connection -net VDD -pin_pattern {^(VDD|vdd)$} -power; add_global_connection -net VSS -pin_pattern {^(VSS|gnd)$} -ground; global_connect
set_voltage_domain -name CORE -power VDD -ground VSS
define_pdn_grid -name top -voltage_domains CORE
add_pdn_stripe -grid top -layer metal1 -width 0.17 -pitch 2.8 -offset 0 -followpins
add_pdn_stripe -grid top -layer metal4 -width 0.48 -pitch 56.0 -offset 2
add_pdn_stripe -grid top -layer metal7 -width 1.40 -pitch 40.0 -offset 2
add_pdn_connect -grid top -layers {metal1 metal4}
add_pdn_connect -grid top -layers {metal4 metal7}
define_pdn_grid -name ram -voltage_domains CORE -macro -orient {R0 R180 MX MY} -halo {2 2 2 2} -default -grid_over_boundary
add_pdn_stripe -grid ram -layer metal5 -width 0.93 -pitch 20.0 -offset 2
add_pdn_stripe -grid ram -layer metal6 -width 0.93 -pitch 20.0 -offset 2
add_pdn_connect -grid ram -layers {metal4 metal5}
add_pdn_connect -grid ram -layers {metal5 metal6}
add_pdn_connect -grid ram -layers {metal6 metal7}
pdngen
place_pins -hor_layers metal3 -ver_layers metal2
report_design_area
write_db $O/floorplan.odb
exit
