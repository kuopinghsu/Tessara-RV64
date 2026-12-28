# DDR4 controller ddr4_0 with the settings of the vendor's example for this board, ddr4_test (ddr4_0.xci):
# 100 MHz differential input, one MT40A512M16 (8 Gb, 16 bits), DDR4-2400, CL 17, CWL 12, data mask, 4:1 -> 300 MHz user clock.
# Only the user port differs: AXI4 with 128 bits instead of the native one.  The board has the faster MT40A512M16LY-062E;
# the example uses the entry of the -075E, which has the same organisation and more relaxed timing.
create_ip -name ddr4 -vendor xilinx.com -library ip -module_name ddr4_0
set_property -dict [list \
  CONFIG.System_Clock {Differential} \
  CONFIG.Reference_Clock {Differential} \
  CONFIG.Debug_Signal {Disable} \
  CONFIG.C0.ControllerType {DDR4_SDRAM} \
  CONFIG.C0.DDR4_PhyClockRatio {4:1} \
  CONFIG.C0.DDR4_TimePeriod {833} \
  CONFIG.C0.DDR4_InputClockPeriod {9996} \
  CONFIG.C0.DDR4_MemoryType {Components} \
  CONFIG.C0.DDR4_MemoryPart {MT40A512M16HA-075E} \
  CONFIG.C0.DDR4_DataWidth {16} \
  CONFIG.C0.DDR4_DataMask {DM_NO_DBI} \
  CONFIG.C0.DDR4_CasLatency {17} \
  CONFIG.C0.DDR4_CasWriteLatency {12} \
  CONFIG.C0.DDR4_BurstLength {8} \
  CONFIG.C0.DDR4_BurstType {Sequential} \
  CONFIG.C0.DDR4_ChipSelect {true} \
  CONFIG.C0.DDR4_Mem_Add_Map {ROW_COLUMN_BANK} \
  CONFIG.C0.DDR4_Ordering {Normal} \
  CONFIG.C0.DDR4_OnDieTermination {RZQ/6} \
  CONFIG.C0.DDR4_OutputDriverImpedenceControl {RZQ/7} \
  CONFIG.C0.BANK_GROUP_WIDTH {1} \
  CONFIG.C0.DDR4_AxiSelection {true} \
] [get_ips ddr4_0]
# these exist only once the AXI port is selected
set_property -dict [list \
  CONFIG.C0.DDR4_AxiDataWidth {128} \
  CONFIG.C0.DDR4_AxiIDWidth {4} \
  CONFIG.C0.DDR4_AxiAddressWidth {30} \
  CONFIG.C0.DDR4_AxiNarrowBurst {false} \
  CONFIG.C0.DDR4_AxiArbitrationScheme {RD_PRI_REG} \
] [get_ips ddr4_0]
