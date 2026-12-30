# step 6: wire extraction, timing with the real clock tree and wires, DEF for the stream-out
#         -> chip.def, chip.spef, chip.v, final.rpt
source /syn/setup.tcl
load_db $O/route.odb
real_clock
write_def $O/chip.def; write_verilog $O/chip.v; write_sdc $O/chip.sdc
define_process_corner -ext_model_index 0 X
extract_parasitics -ext_model_file $P/rcx_patterns.rules
write_spef $O/chip.spef; read_spef $O/chip.spef; say "wires extracted"
timing "extracted wires"
say "hold: worst slack [format %.3f [expr {[sta::worst_slack_cmd min] * 1e9}]] ns, total [format %.2f [expr {[sta::total_negative_slack_cmd min] * 1e9}]] ns"
report_checks -path_delay max -fields {slew cap fanout} -digits 3
report_clock_skew; report_check_types -max_slew -max_capacitance -violators
report_power; report_design_area; report_cell_usage
groups 8000
exit
