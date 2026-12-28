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
// lv_chip : older top level for place and route, the core with its SRAM macros
//
// The macros are black boxes (abstracts made by macros.py).  They belong to older models of the
// memories, which no longer fit the ports of the core; rtl/lv_top.sv is the top level today (see
// docs/layout.md).
//
// The commit trace and the event outputs only serve simulation: they stay open, and synthesis
// removes the logic behind them.
// ============================================================================
module lv_chip import lv_pkg::*; (
  input  logic                clk,
  input  logic                rst_n,
  input  logic [PAW-1:0]      boot_pc,
  input  logic [PAW-1:0]      dram_end,
  input  logic [63:0]         mtime,
  input  logic                irq_msip, irq_mtip, irq_meip, irq_seip,
  output logic                wfi_idle,
  output logic                m_arvalid,
  input  logic                m_arready,
  output logic [PAW-1:0]      m_araddr,
  output logic [AXI_IDW-1:0]  m_arid,
  output logic [7:0]          m_arlen,
  output logic [2:0]          m_arsize,
  output logic [1:0]          m_arburst,
  input  logic                m_rvalid,
  output logic                m_rready,
  input  logic [AXI_DW-1:0]   m_rdata,
  input  logic [AXI_IDW-1:0]  m_rid,
  input  logic [1:0]          m_rresp,
  input  logic                m_rlast,
  output logic                m_awvalid,
  input  logic                m_awready,
  output logic [PAW-1:0]      m_awaddr,
  output logic [AXI_IDW-1:0]  m_awid,
  output logic [7:0]          m_awlen,
  output logic [2:0]          m_awsize,
  output logic [1:0]          m_awburst,
  output logic                m_wvalid,
  input  logic                m_wready,
  output logic [AXI_DW-1:0]   m_wdata,
  output logic [AXI_DW/8-1:0] m_wstrb,
  output logic                m_wlast,
  input  logic                m_bvalid,
  output logic                m_bready,
  input  logic [AXI_IDW-1:0]  m_bid,
  input  logic [1:0]          m_bresp
);
  ic_tag_req_t           qit;  ic_tag_rd_t            rit;
  ic_dat_req_t           qid;  ic_dat_rd_t            rid;
  dc_tag_req_t [NLP-1:0] qdt;  dc_tag_rd_t [NLP-1:0]  rdt;
  dc_dat_req_t [NLP-1:0] qdd;  dc_dat_rd_t [NLP-1:0]  rdd;
  stlb_req_t             qtl;  stlb_rd_t              rtl;
  btb_req_t              qbt;  btb_rd_t               rbt;
  bht_req_t              qbh;  bht_rd_t               rbh;
  tage_req_t             qtg;  tage_rd_t              rtg;

  lv_core u_core (
    .clk, .rst_n, .boot_pc, .dram_end, .mtime, .irq_msip, .irq_mtip, .irq_meip, .irq_seip, .wfi_idle,
    .m_arvalid, .m_arready, .m_araddr, .m_arid, .m_arlen, .m_arsize, .m_arburst,
    .m_rvalid, .m_rready, .m_rdata, .m_rid, .m_rresp, .m_rlast,
    .m_awvalid, .m_awready, .m_awaddr, .m_awid, .m_awlen, .m_awsize, .m_awburst,
    .m_wvalid, .m_wready, .m_wdata, .m_wstrb, .m_wlast, .m_bvalid, .m_bready, .m_bid, .m_bresp,
    .sram_ic_tag_req(qit), .sram_ic_tag_rd(rit), .sram_ic_dat_req(qid), .sram_ic_dat_rd(rid),
    .sram_dc_tag_req(qdt), .sram_dc_tag_rd(rdt), .sram_dc_dat_req(qdd), .sram_dc_dat_rd(rdd),
    .sram_stlb_req(qtl), .sram_stlb_rd(rtl), .sram_btb_req(qbt), .sram_btb_rd(rbt),
    .sram_bht_req(qbh), .sram_bht_rd(rbh), .sram_tage_req(qtg), .sram_tage_rd(rtg),
    .trace(), .trace_wd(), .trace_trap(), .trace_int(), .trace_cause(), .trace_epc(),
    .trace_st_v(), .trace_st_pa(), .trace_st_mask(), .trace_st_data(), .perf());

  lvram_ic_tag u_ic_tag (.clk, .en(qit.en), .we(qit.we), .wmask(qit.wmask), .addr(qit.addr), .wdata(qit.wdata), .rdata(rit));
  for (genvar w = 0; w < IC_WAYS; w++) begin : g_icw
    for (genvar b = 0; b < 4; b++) begin : g_b
      lvram_ic_dat u_ic_dat (.clk, .en(qid.en[w][b]), .we(qid.we), .wmask(1'b1), .addr(qid.addr), .wdata(qid.wdata[b]), .rdata(rid[w][b]));
    end
  end
  for (genvar c = 0; c < NLP; c++) begin : g_dcc
    lvram_dc_tag u_dc_tag (.clk, .en(qdt[c].en), .we(qdt[c].we), .wmask(qdt[c].wmask), .addr(qdt[c].addr), .wdata(qdt[c].wdata), .rdata(rdt[c]));
    for (genvar w = 0; w < DC_WAYS; w++) begin : g_w
      lvram_dc_dat u_dc_dat (.clk, .en(qdd[c].en[w]), .we(qdd[c].we[w]), .wmask(qdd[c].wmask), .addr(qdd[c].addr), .wdata(qdd[c].wdata), .rdata(rdd[c][w]));
    end
  end
  lvram_stlb u_stlb (.clk, .en(qtl.en), .we(qtl.we), .wmask(qtl.wmask), .addr(qtl.addr), .wdata(qtl.wdata), .rdata(rtl));
  for (genvar w = 0; w < 2; w++) begin : g_btb
    lvram_btb u_btb (.clk, .ren(qbt.ren), .raddr(qbt.raddr), .rdata(rbt[w]), .wen(qbt.wen[w]), .wmask(1'b1), .waddr(qbt.waddr), .wdata(qbt.wdata));
  end
  lvram_bht u_bht (.clk, .ren(qbh.ren), .raddr(qbh.raddr), .rdata(rbh), .wen(qbh.wen), .wmask(qbh.wmask), .waddr(qbh.waddr), .wdata(qbh.wdata));
  for (genvar t = 0; t < TG_N; t++) begin : g_tage
    lvram_tage u_tage (.clk, .ren(qtg.ren), .raddr(qtg.raddr[t]), .rdata(rtg[t]), .wen(qtg.wen[t]), .wmask(1'b1), .waddr(qtg.waddr[t]), .wdata(qtg.wdata[t]));
  end
endmodule
