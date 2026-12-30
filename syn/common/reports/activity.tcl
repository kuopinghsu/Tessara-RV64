set activity $::env(PPA_ACTIVITY)
if {![string is double -strict $activity] || $activity < 0 || $activity > 1} {
  error "PPA_ACTIVITY must be between 0 and 1"
}
set_power_activity -global -activity $activity -duty 0.5
set_power_activity -input_ports [get_ports {rst_n dbg_rst_n jtag_trst_n}] -activity 0 -duty 1
puts "Power at the routed design clock with $activity transitions per cycle and 0.5 duty"
report_power -digits 6
