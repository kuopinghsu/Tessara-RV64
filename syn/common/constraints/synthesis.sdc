# Pre-layout timing. Use a common core clock and zero board delay on synchronous I/O.
if {[info exists clock_high_ps]} {
  create_clock -name core -period $period -waveform [list 0 $clock_high_ps] [get_ports clk]
} else {
  create_clock -name core -period $period [get_ports clk]
}
set inputs [get_ports {mtime* m_arready m_rvalid m_rdata* m_rid* m_rresp* m_rlast m_awready m_wready m_bvalid m_bid* m_bresp*}]
set_input_delay 0 -clock core $inputs
set_output_delay 0 -clock core [all_outputs]
set_driving_cell -lib_cell $driver $inputs
set_load 5 [all_outputs]
# Straps and externally asynchronous inputs are outside the core setup analysis.
set_false_path -from [get_ports {rst_n boot_pc* dram_end* irq_* dbg_rst_n jtag_tck jtag_tms jtag_tdi jtag_trst_n}]
