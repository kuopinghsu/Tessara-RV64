// ============================================================================
// Copyright 2026 Kuoping Hsu
// SPDX-License-Identifier: Apache-2.0
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// ============================================================================
// tb_top : simulation wrapper around lv_top, in place of tb_top.sv (make TOP=1)
//
// The core with the OpenRAM macros, modelled in lvram_model.sv.  lv_top leaves the trace of the
// core open, so it is taken from inside.  The assertions about the core are in tb_top.sv only.
// ============================================================================
module tb_top import lv_pkg::*; (
  input  logic          clk, rst_n,
  input  logic [39:0]   boot_pc, dram_end,
  input  logic [63:0]   mtime,
  input  logic          irq_msip, irq_mtip, irq_meip, irq_seip,
  output logic          wfi_idle,
  output logic          arvalid, input logic arready, output logic [39:0] araddr, output logic [AXI_IDW-1:0] arid,
  output logic [7:0]    arlen, output logic [2:0] arsize, output logic [1:0] arburst,
  input  logic          rvalid, output logic rready, input logic [127:0] rdata, input logic [AXI_IDW-1:0] rid,
  input  logic [1:0]    rresp, input logic rlast,
  output logic          awvalid, input logic awready, output logic [39:0] awaddr, output logic [AXI_IDW-1:0] awid,
  output logic [7:0]    awlen, output logic [2:0] awsize, output logic [1:0] awburst,
  output logic          wvalid, input logic wready, output logic [127:0] wdata, output logic [15:0] wstrb, output logic wlast,
  input  logic          bvalid, output logic bready, input logic [AXI_IDW-1:0] bid, input logic [1:0] bresp,
  // commit
  output logic [3:0]    c_v, c_rdv, c_fp, c_rvc,       // [DW-1:0] are used
  output logic [3:0]    c_misp,       // branch that was predicted wrong, see --btrace
  output logic [4:0]    c_rd   [0:3],
  output logic [63:0]   c_pc   [0:3],
  output logic [63:0]   c_wd   [0:3],
  output logic [31:0]   c_inst [0:3],
  output logic          tr_v, tr_int, output logic [4:0] tr_cause, output logic [63:0] tr_epc,
  output logic          st_v, output logic [39:0] st_pa, output logic [7:0] st_mask, output logic [63:0] st_data,
  output logic [1:0]    prv,
  output logic [11:0]   perf,
  output logic [3:0]    nstart,       // instructions that leave the queues in this cycle
  output logic [6:0]    pmp_n,        // number of PMP entries, for the reference model
  output logic [4:0]    hpm_n,        // number of event counters, for the reference model
  output logic [2:0]    dw,           // instructions per cycle
  output logic [63:0]   evs    [0:127],  // how often each event has happened outside of debug mode, see lv_pkg.sv
  // debugging
  input  logic          dbg_rst_n, jtag_tck, jtag_tms, jtag_tdi, jtag_trst_n,
  output logic          jtag_tdo, ndmreset, dbg_clk_req,
  output logic          dbg_in,       // debug mode is entered at tr_epc
  output logic          dbg,          // debug mode
  output logic          xtval_v,
  output logic [63:0]   mtval, stval
);
  assign pmp_n = 7'(PMP_N);
  assign hpm_n = 5'(HPM_N);
  assign dw    = 3'(DW);
  always_ff @(posedge clk)
    for (int k = 0; k < EVT_N; k++)
      evs[k] <= !rst_n ? '0 : u_top.u_core.dbg ? evs[k] : evs[k] + 64'(evt_num(u_top.u_core.hpm_ev, EVT_S'(k)));
  lv_top u_top (
    .clk, .rst_n, .boot_pc, .dram_end, .mtime, .irq_msip, .irq_mtip, .irq_meip, .irq_seip, .wfi_idle,
    .dbg_rst_n, .jtag_tck, .jtag_tms, .jtag_tdi, .jtag_trst_n, .jtag_tdo, .jtag_tdo_oe(), .ndmreset, .dbg_clk_req,
    .m_arvalid(arvalid), .m_arready(arready), .m_araddr(araddr), .m_arid(arid), .m_arlen(arlen), .m_arsize(arsize), .m_arburst(arburst),
    .m_rvalid(rvalid), .m_rready(rready), .m_rdata(rdata), .m_rid(rid), .m_rresp(rresp), .m_rlast(rlast),
    .m_awvalid(awvalid), .m_awready(awready), .m_awaddr(awaddr), .m_awid(awid), .m_awlen(awlen), .m_awsize(awsize), .m_awburst(awburst),
    .m_wvalid(wvalid), .m_wready(wready), .m_wdata(wdata), .m_wstrb(wstrb), .m_wlast(wlast),
    .m_bvalid(bvalid), .m_bready(bready), .m_bid(bid), .m_bresp(bresp));

  assign {dbg, dbg_in} = {u_top.u_core.dbg, u_top.u_core.trace_dbg};
  trace_t [DW-1:0]     t;
  logic [DW-1:0][63:0] wd;
  assign t  = u_top.u_core.trace;
  assign wd = u_top.u_core.trace_wd;
  always_comb
    for (int k = 0; k < 4; k++) begin
      {c_v[k], c_rdv[k], c_fp[k], c_rvc[k], c_rd[k], c_pc[k], c_inst[k], c_wd[k]} = '0;
      if (k < DW) begin
        {c_v[k], c_rdv[k], c_fp[k], c_rvc[k]} = {t[k%DW].v, t[k%DW].rd_v, t[k%DW].rd_fp, t[k%DW].rvc};
        c_rd[k] = t[k%DW].rd; c_pc[k] = t[k%DW].pc; c_inst[k] = t[k%DW].inst; c_wd[k] = wd[k%DW];
      end
    end
  assign {tr_v, tr_int, tr_cause, tr_epc} = {u_top.u_core.trace_trap, u_top.u_core.trace_int, u_top.u_core.trace_cause, u_top.u_core.trace_epc};
  assign {st_v, st_pa, st_mask, st_data}  = {u_top.u_core.trace_st_v, u_top.u_core.trace_st_pa, u_top.u_core.trace_st_mask, u_top.u_core.trace_st_data};
  logic [ROB_N-1:0] mis;  // branches that were predicted wrong, by their place in the reorder buffer
  always_ff @(posedge clk)
    for (int n = 0; n < NBR; n++) if (u_top.u_core.br_v[n]) mis[u_top.u_core.br_robn[n][ROB_W-1:0]] <= u_top.u_core.br_misp[n];
  always_comb begin
    c_misp = '0;
    for (int k = 0; k < DW; k++) c_misp[k] = mis[u_top.u_core.u_rob.h[k]];
  end
  assign prv  = u_top.u_core.prv;
  assign {xtval_v, mtval, stval} = {1'b1, u_top.u_core.u_csr.mtval, u_top.u_core.u_csr.stval};
  assign perf = u_top.u_core.perf;
  assign nstart = 4'($countones({u_top.u_core.s_v, u_top.u_core.sm_v, u_top.u_core.sf_v}));
endmodule
