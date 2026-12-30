# The DDR4 IP and xpm_fifo_axif supply their own timing constraints.
set core_clock [get_clocks -of_objects [get_pins u_bufg/O]]
set core_period [get_property PERIOD $core_clock]

# J7 probe timing budget at the FPGA pins (ns). The probe launches TMS/TDI on
# falling TCK and samples TDO on rising TCK. Allow ten core cycles per TCK half.
# TCK is sampled as data, so its reference clock is virtual at the FPGA pin.
set tck_period [expr {20 * $core_period}]
create_clock -name j7_tck -period $tck_period
set tck_input [get_ports jtag_tck]
set jtag_inputs [get_ports {jtag_tms jtag_tdi}]
set jtag_output [get_ports jtag_tdo]
set probe_input_max 10.000
set_input_delay -clock j7_tck 0.000 $tck_input
set_input_delay -clock j7_tck -clock_fall -add_delay 0.000 $tck_input
set_input_delay -clock j7_tck -clock_fall -min 0.000 $jtag_inputs
set_input_delay -clock j7_tck -clock_fall -max $probe_input_max $jtag_inputs
set_output_delay -clock j7_tck -min -2.000 $jtag_output
set_output_delay -clock j7_tck -max 10.000 $jtag_output

# The TAP oversamples TCK in the core clock domain. Use datapath budgets across
# the boundary since the clocks have independent phase. Vivado includes the
# external I/O delay in each budget. Reserve one cycle for TCK ingress and four
# more for the TAP to update TDO after a falling edge (docs/interfaces.md).
set_max_delay -datapath_only -from $tck_input -to $core_clock $core_period
set_max_delay -datapath_only -from $jtag_inputs -to $core_clock [expr {$core_period + $probe_input_max}]
set_max_delay -datapath_only -from $core_clock -to $jtag_output [expr {$tck_period / 2 - 5 * $core_period}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -regexp {.*u_dbg/(ck_reg\[[012]\]|(ms|di|pr|cr)_reg\[[01]\])}]

# UART and LEDs have no external sampling clock. Bound their FPGA pad paths.
set_max_delay -datapath_only -from [get_ports uart_rxd] -to $core_clock $core_period
set_max_delay -datapath_only -from $core_clock -to [get_ports {uart_txd led[*]}] [expr {2 * $core_period}]

# DDR4 RESET_n is asynchronous at the memory. The IP sequences it during initialization.
set_false_path -to [get_ports c0_ddr4_reset_n]

# The core reset and the DDR4-ready flag both go into synchronizers.
set_false_path -to [get_pins {por_s_reg[*]/CLR}]
set_false_path -to [get_pins {calib_s_reg[0]/D}]
