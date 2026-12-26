# lv_top: one clock.  It is high for HIGH_PS only: the memories start to read and write with the falling edge and need the
# rest of the cycle for it, while the flip-flops use the rising edge alone.
# The bus gets 40 % of a cycle outside the chip in each direction.  'bus' is the clock outside; with the real clock tree it
# is as late as the average register (setup.tcl).
set T [expr {$::env(PERIOD_PS) / 1000.0}]
set H [expr {$::env(HIGH_PS) / 1000.0}]
create_clock -name clk -period $T -waveform [list 0 $H] [get_ports clk]
create_clock -name bus -period $T -waveform [list 0 $H]
set_input_delay  [expr {0.4 * $T}] -clock bus [get_ports {mtime* m_arready m_rvalid m_rdata* m_rid* m_rresp* m_rlast m_awready m_wready m_bvalid m_bid* m_bresp*}]
set_output_delay [expr {0.4 * $T}] -clock bus [all_outputs]
# reset is synchronised outside and held for many cycles; straps are quasi-static; the interrupts, JTAG and the reset of lv_dbg are
# asynchronous and have synchronizers
set_false_path -from [get_ports {rst_n boot_pc* dram_end* irq_* dbg_rst_n jtag_tck jtag_tms jtag_tdi jtag_trst_n}]
set_driving_cell -lib_cell BUF_X4 [all_inputs]
set_load 5 [all_outputs]
