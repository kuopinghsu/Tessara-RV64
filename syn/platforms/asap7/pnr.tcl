set step $::env(STEP)
set_thread_count $::env(THREADS)
set stage_input [dict create place floorplan cts place groute cts route groute finish route]

if {$step ne "route"} {
  read_liberty /out/stdcell_$::env(ROUTE_CORNER).lib
  read_liberty /out/lvram_TC.lib
  set_cmd_units -time ps -capacitance fF
}
if {$step eq "floorplan"} {
  read_lef /pdk/lef/asap7_tech_1x_201209.lef
  read_lef /pdk/lef/asap7sc7p5t_28_R_1x_220121a.lef
  foreach macro {fakeram7_64x28 fakeram_64x20 fakeregfile_128x64} {
    read_lef /pdk/lef/$macro.lef
  }
  read_verilog /out/netlist.v
  link_design lv_top
} else {
  read_db /out/[dict get $stage_input $step].odb
}
if {$step ne "route"} {
  set period $::env(PERIOD_PS)
  set driver BUFx2_ASAP7_75t_R
  source /syn/common/constraints/synthesis.sdc
  source /pdk/setRC.tcl
}
if {$step in {groute finish}} {
  set_propagated_clock [all_clocks]
}

switch -- $step {
  floorplan {
    set block [ord::get_db_block]
    set unit [$block getDbUnitsPerMicron]
    set area 0.0
    set macros {}
    foreach inst [$block getInsts] {
      set master [$inst getMaster]
      set w [expr {double([$master getWidth]) / $unit}]
      set h [expr {double([$master getHeight]) / $unit}]
      if {[$master isBlock]} {
        dict set macros [$inst getName] [list $w $h]
        set w [expr {$w + 4.0}]
        set h [expr {$h + 4.0}]
      }
      set area [expr {$area + $w * $h}]
    }
    if {[dict size $macros] == 0} { error "The ASAP7 physical netlist contains no routable FakeRAM macros" }
    set side [expr {ceil(sqrt($area / 0.35))}]
    initialize_floorplan -site asap7sc7p5t +        -die_area [list 0 0 [expr {$side + 20}] [expr {$side + 20}]] +        -core_area [list 10 10 [expr {$side + 10}] [expr {$side + 10}]]
    source /pdk/openRoad/make_tracks.tcl
    place_pins -hor_layers M4 -ver_layers M5
    # A row layout keeps banks of the same logical memory adjacent and reserves
    # channels for pin access. Hier-RTLMP can crash while partitioning this flat netlist.
    set pitch 0.144
    set left  [expr {ceil(12.0 / $pitch) * $pitch}]
    set right [expr {$side + 8.0}]
    set x $left
    set y $left
    set row_height 0.0
    foreach name [lsort -dictionary [dict keys $macros]] {
      lassign [dict get $macros $name] w h
      if {$x + $w > $right} {
        set x $left
        set y [expr {ceil(($y + $row_height + 4.0) / $pitch) * $pitch}]
        set row_height 0.0
      }
      if {$x + $w > $right || $y + $h > $right} {
        error "FakeRAM macro $name does not fit the ASAP7 floorplan"
      }
      set pattern [string map {\[ \\\[ \] \\\]} [string map {\\ {}} $name]]
      place_macro -macro_name $pattern -location [list $x $y] -orientation R0 -exact
      set x [expr {ceil(($x + $w + 4.0) / $pitch) * $pitch}]
      set row_height [expr {max($row_height, $h)}]
    }
    foreach inst [$block getInsts] {
      if {[[$inst getMaster] isBlock] && ![$inst isPlaced]} {
        error "Macro [$inst getName] is unplaced"
      }
    }
    repair_tie_fanout -separation 0 TIEHIx1_ASAP7_75t_R/H
    repair_tie_fanout -separation 0 TIELOx1_ASAP7_75t_R/L
    set ::env(TAP_CELL_NAME) TAPCELL_ASAP7_75t_R
    set ::env(MACRO_ROWS_HALO_X) 2
    set ::env(MACRO_ROWS_HALO_Y) 2
    source /pdk/openRoad/tapcell.tcl
    add_global_connection -net VDD -pin_pattern ^VDD$ -power
    add_global_connection -net VSS -pin_pattern ^VSS$ -ground
    global_connect
    source /pdk/openRoad/pdn/grid_strategy-M1-M2-M5-M6.tcl
    pdngen
  }
  place {
    global_placement -density 0.48 -timing_driven
    estimate_parasitics -placement
    repair_design
    detailed_placement
    check_placement
  }
  cts {
    clock_tree_synthesis -root_buf BUFx8_ASAP7_75t_R -buf_list {BUFx2_ASAP7_75t_R BUFx4_ASAP7_75t_R BUFx8_ASAP7_75t_R}
    set_propagated_clock [all_clocks]
    estimate_parasitics -placement
    repair_clock_nets
    detailed_placement
    estimate_parasitics -placement
    repair_timing -setup
    repair_timing -hold
    detailed_placement
    check_placement
  }
  groute {
    set_global_routing_layer_adjustment M2-M7 0.25
    set_routing_layers -signal M2-M7 -clock M4-M7
    global_route -guide_file /out/route.guide
    estimate_parasitics -global_routing
    global_route -start_incremental
    repair_timing -setup
    repair_timing -hold
    detailed_placement
    global_route -end_incremental -guide_file /out/route.guide
    check_placement
  }
  route {
    detailed_route -output_drc /out/route_drc.rpt -droute_end_iter 40
    filler_placement {FILLER_ASAP7_75t_R FILLERxp5_ASAP7_75t_R}
    global_connect
    check_placement
  }
  finish {
    define_process_corner -ext_model_index 0 nominal_rc
    extract_parasitics -ext_model_file /pdk/rcx_patterns.rules
    write_spef /out/chip.spef
    read_spef /out/chip.spef
    write_def /out/chip.def
    write_verilog /out/chip.v
    write_sdc /out/chip.sdc
    report_worst_slack -max -digits 3
    report_worst_slack -min -digits 3
    report_checks -path_delay max -fields {slew cap fanout} -digits 3
  }
}
if {$step ne "finish"} {
  write_db /out/$step.odb
}
