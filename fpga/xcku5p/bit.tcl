# Synthesis, placement and routing for the XCKU5P board; called by flow.tcl
#   out: folder of the results, with the Vivado project in vivado/    mhz: clock of the core    defs: options of the core
set part xcku5p-ffvb676-2-i
set full [expr {"LV_ISSUE=4" in $defs}]                  ;# this core nearly fills the FPGA: small is more important than fast
boot
create_project -force $name $out/vivado -part $part
# The source manifests list the packages before their consumers.
set_property source_mgmt_mode None [current_project]
set_property target_language Verilog [current_project]
set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]
add_files -norecurse [concat [files $root/rtl] $root/rtl/lv_top.sv [files $here/rtl] $here/xcku5p/lv_xcku5p.sv]
add_files -norecurse $out/boot.mem
set_property file_type {Memory File} [get_files boot.mem]
add_files -fileset constrs_1 -norecurse $here/xcku5p/pins.xdc
add_files -fileset constrs_1 -norecurse $here/xcku5p/timing.xdc
set_property USED_IN_SYNTHESIS false [get_files timing.xdc]
set_property top lv_xcku5p [current_fileset]
set_property verilog_define $defs [current_fileset]
set_property generic "MHZ=$mhz" [current_fileset]

source $here/xcku5p/ddr4.tcl
# from the JTAG cable of the FPGA to lv_soc_load; run.tcl never has more than one transfer under way, and a queue of 1 is 5,500 LUTs smaller
set q [expr {$full ? 1 : 16}]
create_ip -name jtag_axi -vendor xilinx.com -library ip -module_name jtag_axi_0
set_property -dict [list CONFIG.PROTOCOL {0} CONFIG.M_HAS_BURST {1} CONFIG.M_AXI_DATA_WIDTH {64} CONFIG.M_AXI_ADDR_WIDTH {32} CONFIG.M_AXI_ID_WIDTH {1} \
  CONFIG.WR_TXN_QUEUE_LENGTH $q CONFIG.RD_TXN_QUEUE_LENGTH $q] [get_ips jtag_axi_0]
generate_target all [get_ips]

# The generation of the DDR4 PHY in opt_design fails now and then, because Vivado 2024.1 cannot read one of its own files, each time
# another one.  The next try finds it.
proc phy_failed {r} {
  set f [open [get_property DIRECTORY [get_runs $r]]/runme.log]; set l [read $f]; close $f
  return [regexp {ERROR: \[Mig 66-119\]} $l]
}
proc step_run {r jobs {to {}}} {
  for {set try 1} {1} {incr try} {
    launch_runs $r -jobs $jobs {*}$to
    wait_on_runs -quiet $r
    set s [get_property STATUS [get_runs $r]]
    say "$r: $s"
    if {$try == 4 || [get_property PROGRESS [get_runs $r]] eq "100%" || ![phy_failed $r]} break
    say "$r: Vivado could not generate the DDR4 PHY, once more"
    reset_run $r
  }
  if {[get_property PROGRESS [get_runs $r]] ne "100%"} { error "$r failed, see [get_property DIRECTORY [get_runs $r]]/runme.log" }
}
# With 4 issues Flow_AreaOptimized_high did not end in 80 minutes, and each thread of the synthesis needs up to 3 GB
set_param general.maxThreads [expr {min($jobs, $full ? 2 : 8)}]
set_property strategy [expr {$full ? "Vivado Synthesis Defaults" : "Flow_PerfOptimized_high"}] [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY rebuilt [get_runs synth_1]
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
if {$full} { set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE ExploreArea [get_runs impl_1] }
say "synthesis, $mhz MHz, $defs"
step_run synth_1 $jobs
set_param general.maxThreads [expr {min($jobs, 8)}]
say "placement and routing"
step_run impl_1 $jobs {-to_step write_bitstream}

open_run impl_1
report_timing_summary -max_paths 10 -file $out/timing.rpt
report_utilization -file $out/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 5 -file $out/utilization_hier.rpt
report_cdc -details -file $out/cdc.rpt
report_drc -file $out/drc.rpt
set dir [get_property DIRECTORY [get_runs impl_1]]
file copy -force $dir/lv_xcku5p.bit $out/$name.bit
if {[file exists $dir/lv_xcku5p.ltx]} { file copy -force $dir/lv_xcku5p.ltx $out/$name.ltx }
set wns [get_property SLACK [lindex [get_timing_paths -setup] 0]]
set whs [get_property SLACK [lindex [get_timing_paths -hold] 0]]
set core [get_property SLACK [lindex [get_timing_paths -setup -group [get_clocks -of_objects [get_nets clk]]] 0]]
say "core at $mhz MHz: slack $core ns; all clocks: setup $wns ns, hold $whs ns"
say "$out/$name.bit"
if {$wns < 0 || $whs < 0} { error "the timing is not met: the bitstream may not work.  See $out/timing.rpt, or try a lower MHZ" }
