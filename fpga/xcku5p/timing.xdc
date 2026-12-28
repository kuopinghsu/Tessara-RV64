# The clocks come from the DDR4 controller, which has its own constraints, and the ones of the clock crossing from xpm_fifo_axif.
# JTAG, UART and LEDs are slow, and the inputs have synchronizers: any delay will do.  For TDO it adds to the four periods
# of clk of the debug module, see docs/interfaces.md.
set_false_path -from [get_ports {uart_rxd jtag_tck jtag_tms jtag_tdi jtag_trst_n}]
set_false_path -to [get_ports {uart_txd jtag_tdo led_n[*]}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -regexp {.*u_dbg/(ck_reg\[[012]\]|(ms|di|tr|pr|cr)_reg\[[01]\])}]
# reset of the core domain and the ready flag of the DDR4 controller: both go into synchronizers
set_false_path -to [get_pins {por_s_reg[*]/CLR}]
set_false_path -to [get_pins {calib_s_reg[0]/D}]
