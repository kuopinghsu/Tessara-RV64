# DDR4 controller from 23_ddr4_axi_ip_example (ddr4_0.xci).
# 100 MHz differential input, two x16 MT40A512M16LY-075 devices, DDR4-2666, CL 19,
# CWL 14, data mask, and a 333.333 MHz user clock. Use the core's 128-bit AXI width.
create_ip -name ddr4 -vendor xilinx.com -library ip -module_name ddr4_0
set_property -dict [list \
  CONFIG.System_Clock {Differential} \
  CONFIG.Reference_Clock {Differential} \
  CONFIG.Debug_Signal {Disable} \
  CONFIG.C0.ControllerType {DDR4_SDRAM} \
  CONFIG.C0.DDR4_PhyClockRatio {4:1} \
  CONFIG.C0.DDR4_TimePeriod {750} \
  CONFIG.C0.DDR4_InputClockPeriod {10000} \
  CONFIG.C0.DDR4_MemoryType {Components} \
  CONFIG.C0.DDR4_MemoryPart {MT40A512M16LY-075} \
  CONFIG.C0.DDR4_DataWidth {32} \
  CONFIG.C0.DDR4_DataMask {DM_NO_DBI} \
  CONFIG.C0.DDR4_CasLatency {19} \
  CONFIG.C0.DDR4_CasWriteLatency {14} \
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
# these exist only once the AXI port is selected.  ID: 4 bits, 5 with 16 miss registers (AXI_IDW in rtl/lv_pkg.sv)
set_property -dict [list \
  CONFIG.C0.DDR4_AxiDataWidth {128} \
  CONFIG.C0.DDR4_AxiIDWidth [expr {"LV_MSHR_N=16" in $defs ? 5 : 4}] \
  CONFIG.C0.DDR4_AxiAddressWidth {31} \
  CONFIG.C0.DDR4_AxiNarrowBurst {false} \
  CONFIG.C0.DDR4_AxiArbitrationScheme {RD_PRI_REG} \
] [get_ips ddr4_0]
