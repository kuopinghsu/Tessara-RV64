// ============================================================================
// Simulation wrapper for lv_top, in place of tb_top.sv (make TOP=1): the core with the OpenRAM macros, modelled
// in lvram_model.sv.  lv_top leaves the trace of the core open, so it is taken from inside.  The assertions about
// the core are in tb_top.sv only.
// ============================================================================
module tb_top import lv_pkg::*; (
  input  logic          clk, rst_n,
  input  logic [39:0]   boot_pc, dram_end,
  input  logic [63:0]   mtime,
  input  logic          irq_msip, irq_mtip, irq_meip, irq_seip,
  output logic          wfi_idle,
  output logic          arvalid, input logic arready, output logic [39:0] araddr, output logic [3:0] arid,
  output logic [7:0]    arlen, output logic [2:0] arsize, output logic [1:0] arburst,
  input  logic          rvalid, output logic rready, input logic [127:0] rdata, input logic [3:0] rid,
  input  logic [1:0]    rresp, input logic rlast,
  output logic          awvalid, input logic awready, output logic [39:0] awaddr, output logic [3:0] awid,
  output logic [7:0]    awlen, output logic [2:0] awsize, output logic [1:0] awburst,
  output logic          wvalid, input logic wready, output logic [127:0] wdata, output logic [15:0] wstrb, output logic wlast,
  input  logic          bvalid, output logic bready, input logic [3:0] bid, input logic [1:0] bresp,
  // commit
  output logic          c0_v, c1_v, c0_rdv, c1_rdv, c0_fp, c1_fp, c0_rvc, c1_rvc,
  output logic [4:0]    c0_rd, c1_rd,
  output logic [63:0]   c0_pc, c1_pc, c0_wd, c1_wd,
  output logic [31:0]   c0_inst, c1_inst,
  output logic          tr_v, tr_int, output logic [4:0] tr_cause, output logic [63:0] tr_epc,
  output logic          st_v, output logic [39:0] st_pa, output logic [7:0] st_mask, output logic [63:0] st_data,
  output logic [1:0]    prv,
  output logic [11:0]   perf,
  output logic [6:0]    pmp_n         // number of PMP entries, for the reference model
);
  assign pmp_n = 7'(PMP_N);
  lv_top u_top (
    .clk, .rst_n, .boot_pc, .dram_end, .mtime, .irq_msip, .irq_mtip, .irq_meip, .irq_seip, .wfi_idle,
    .m_arvalid(arvalid), .m_arready(arready), .m_araddr(araddr), .m_arid(arid), .m_arlen(arlen), .m_arsize(arsize), .m_arburst(arburst),
    .m_rvalid(rvalid), .m_rready(rready), .m_rdata(rdata), .m_rid(rid), .m_rresp(rresp), .m_rlast(rlast),
    .m_awvalid(awvalid), .m_awready(awready), .m_awaddr(awaddr), .m_awid(awid), .m_awlen(awlen), .m_awsize(awsize), .m_awburst(awburst),
    .m_wvalid(wvalid), .m_wready(wready), .m_wdata(wdata), .m_wstrb(wstrb), .m_wlast(wlast),
    .m_bvalid(bvalid), .m_bready(bready), .m_bid(bid), .m_bresp(bresp));

  trace_t [1:0] t;
  assign t = u_top.u_core.trace;
  assign {c0_v, c0_rdv, c0_fp, c0_rvc, c0_rd, c0_pc, c0_inst} = {t[0].v, t[0].rd_v, t[0].rd_fp, t[0].rvc, t[0].rd, t[0].pc, t[0].inst};
  assign {c1_v, c1_rdv, c1_fp, c1_rvc, c1_rd, c1_pc, c1_inst} = {t[1].v, t[1].rd_v, t[1].rd_fp, t[1].rvc, t[1].rd, t[1].pc, t[1].inst};
  assign {c1_wd, c0_wd} = u_top.u_core.trace_wd;
  assign {tr_v, tr_int, tr_cause, tr_epc} = {u_top.u_core.trace_trap, u_top.u_core.trace_int, u_top.u_core.trace_cause, u_top.u_core.trace_epc};
  assign {st_v, st_pa, st_mask, st_data}  = {u_top.u_core.trace_st_v, u_top.u_core.trace_st_pa, u_top.u_core.trace_st_mask, u_top.u_core.trace_st_data};
  assign prv  = u_top.u_core.prv;
  assign perf = u_top.u_core.perf;
endmodule
