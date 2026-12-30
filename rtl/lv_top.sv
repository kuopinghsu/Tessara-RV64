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
// lv_top : the core with its memories and the debug module, the top level for synthesis and layout
//
//   lv_core   the core, with ports for its memories
//   lvram_*   the memories, macros of OpenRAM; sim/lvram_model.sv models them for simulation, and
//             fpga/rtl/lvram_fpga.sv makes them of block RAM and LUT RAM
//   lv_dbg    debug module with the JTAG port
//
// The memories are the OpenRAM macros of syn/memory/openram/macros.py, one for each row of the table in
// lv_pkg.  Their shapes are fixed: after a change of a size in lv_pkg the widths below no longer
// fit, and the macro has to be made again.  This file is not in files.f, which is the core alone.
//
// The enables of the macros are active low.  They take their inputs with the rising clock edge,
// work while the clock is low, and drop the read data after the next rising edge.  That is what the
// core expects (see lv_pkg): each output goes to a register in the core and nowhere else.
//
//     clk        __/~~~\___/~~~\___/~~~\___
//     addr       <A----->                       taken at the first edge
//     dout                 <A--->               valid from the middle of the next cycle, gone after its end
//     register                     <A------     in the core: tq, dq, tag_q, f2_dq, re, ctr, te, srd
//
// The commit trace and the event outputs only serve simulation: they stay open, and synthesis
// removes the logic behind them.
// ============================================================================

module lv_top
  import lv_pkg::*;
(
    input  logic                clk,
    input  logic                rst_n,
    input  logic [     PAW-1:0] boot_pc,
    input  logic [     PAW-1:0] dram_end,
    input  logic [        63:0] mtime,
    input  logic                irq_msip,
    irq_mtip,
    irq_meip,
    irq_seip,
    output logic                wfi_idle,
    // debugging, see lv_dbg: TCK is sampled with clk; dbg_rst_n is the power-on reset, ndmreset asks for rst_n,
    // dbg_clk_req for the clock
    input  logic                dbg_rst_n,
    input  logic                jtag_tck,
    jtag_tms,
    jtag_tdi,
    jtag_trst_n,
    output logic                jtag_tdo,
    jtag_tdo_oe,
    output logic                ndmreset,
    output logic                dbg_clk_req,
    output logic                m_arvalid,
    input  logic                m_arready,
    output logic [     PAW-1:0] m_araddr,
    output logic [ AXI_IDW-1:0] m_arid,
    output logic [         7:0] m_arlen,
    output logic [         2:0] m_arsize,
    output logic [         1:0] m_arburst,
    input  logic                m_rvalid,
    output logic                m_rready,
    input  logic [  AXI_DW-1:0] m_rdata,
    input  logic [ AXI_IDW-1:0] m_rid,
    input  logic [         1:0] m_rresp,
    input  logic                m_rlast,
    output logic                m_awvalid,
    input  logic                m_awready,
    output logic [     PAW-1:0] m_awaddr,
    output logic [ AXI_IDW-1:0] m_awid,
    output logic [         7:0] m_awlen,
    output logic [         2:0] m_awsize,
    output logic [         1:0] m_awburst,
    output logic                m_wvalid,
    input  logic                m_wready,
    output logic [  AXI_DW-1:0] m_wdata,
    output logic [AXI_DW/8-1:0] m_wstrb,
    output logic                m_wlast,
    input  logic                m_bvalid,
    output logic                m_bready,
    input  logic [ AXI_IDW-1:0] m_bid,
    input  logic [         1:0] m_bresp
);
  ic_tag_req_t           qit;
  ic_tag_rd_t            rit;  // q: request, r: read data
  ic_dat_req_t           qid;
  ic_dat_rd_t            rid;
  dc_tag_req_t [NLP-1:0] qdt;
  dc_tag_rd_t  [NLP-1:0] rdt;
  dc_dat_req_t [NLP-1:0] qdd;
  dc_dat_rd_t  [NLP-1:0] rdd;
  stlb_req_t             qtl;
  stlb_rd_t              rtl;
  btb_req_t              qbt;
  btb_rd_t               rbt;
  bht_req_t              qbh;
  bht_rd_t               rbh;
  tage_req_t             qtg;
  tage_rd_t              rtg;

  dbg_req_t              dreq;
  dbg_rsp_t              drsp;
  lv_dbg u_dbg (
      .clk,
      .rst_n     (dbg_rst_n),
      .core_rst_n(rst_n),
      .tck       (jtag_tck),
      .tms       (jtag_tms),
      .tdi       (jtag_tdi),
      .trst_n    (jtag_trst_n),
      .tdo       (jtag_tdo),
      .tdo_oe    (jtag_tdo_oe),
      .ndmreset,
      .clk_req   (dbg_clk_req),
      .req       (dreq),
      .rsp       (drsp)
  );

  lv_core u_core (
      .clk,
      .rst_n,
      .boot_pc,
      .dram_end,
      .mtime,
      .irq_msip,
      .irq_mtip,
      .irq_meip,
      .irq_seip,
      .wfi_idle,
      .dbg_req        (dreq),
      .dbg_rsp        (drsp),
      .m_arvalid,
      .m_arready,
      .m_araddr,
      .m_arid,
      .m_arlen,
      .m_arsize,
      .m_arburst,
      .m_rvalid,
      .m_rready,
      .m_rdata,
      .m_rid,
      .m_rresp,
      .m_rlast,
      .m_awvalid,
      .m_awready,
      .m_awaddr,
      .m_awid,
      .m_awlen,
      .m_awsize,
      .m_awburst,
      .m_wvalid,
      .m_wready,
      .m_wdata,
      .m_wstrb,
      .m_wlast,
      .m_bvalid,
      .m_bready,
      .m_bid,
      .m_bresp,
      .sram_ic_tag_req(qit),
      .sram_ic_tag_rd (rit),
      .sram_ic_dat_req(qid),
      .sram_ic_dat_rd (rid),
      .sram_dc_tag_req(qdt),
      .sram_dc_tag_rd (rdt),
      .sram_dc_dat_req(qdd),
      .sram_dc_dat_rd (rdd),
      .sram_stlb_req  (qtl),
      .sram_stlb_rd   (rtl),
      .sram_btb_req   (qbt),
      .sram_btb_rd    (rbt),
      .sram_bht_req   (qbh),
      .sram_bht_rd    (rbh),
      .sram_tage_req  (qtg),
      .sram_tage_rd   (rtg),
      .trace          (),
      .trace_wd       (),
      .trace_trap     (),
      .trace_int      (),
      .trace_dbg      (),
      .trace_cause    (),
      .trace_epc      (),
      .trace_st_v     (),
      .trace_st_pa    (),
      .trace_st_mask  (),
      .trace_st_data  (),
      .perf           ()
  );

  // ------------------------------------------------- one read/write port
  lvram_ic_tag u_ic_tag (
      .clk0  (clk),
      .csb0  (~qit.en),
      .web0  (~qit.we),
      .wmask0(qit.wmask),
      .addr0 (qit.addr),
      .din0  (qit.wdata),
      .dout0 (rit)
  );

  for (genvar w = 0; w < IC_WAYS; w++) begin : g_icw
    for (genvar b = 0; b < FSB; b++) begin : g_b
      // with two banks only half of the 256 words are used
      lvram_dc_dat u_ic_dat (
          .clk0  (clk),
          .csb0  (~qid.en[b][w]),
          .web0  (~qid.we),
          .wmask0('1),
          .addr0 (8'(qid.addr[b])),
          .din0  (qid.wdata),
          .dout0 (rid[b][w])
      );
    end
  end

  for (genvar c = 0; c < NLP; c++) begin : g_dcc
    for (genvar t = 0; t < DC_WAYS / 4; t++) begin : g_t  // each macro has the tags of four ways
      lvram_dc_tag u_dc_tag (
          .clk0  (clk),
          .csb0  (~qdt[c].en),
          .web0  (~qdt[c].we),
          .wmask0(qdt[c].wmask[4*t+:4]),
          .addr0 (qdt[c].addr),
          .din0  (qdt[c].wdata[4*t+:4]),
          .dout0 (rdt[c][4*t+:4])
      );
    end
    for (genvar w = 0; w < DC_WAYS; w++) begin : g_w
      lvram_dc_dat u_dc_dat (
          .clk0  (clk),
          .csb0  (~qdd[c].en[w]),
          .web0  (~qdd[c].we[w]),
          .wmask0(qdd[c].wmask),
          .addr0 (qdd[c].addr),
          .din0  (qdd[c].wdata),
          .dout0 (rdd[c][w])
      );
    end
  end

  lvram_stlb u_stlb (
      .clk0  (clk),
      .csb0  (~qtl.en),
      .web0  (~qtl.we),
      .wmask0(qtl.wmask),
      .addr0 (qtl.addr),
      .din0  (qtl.wdata),
      .dout0 (rtl)
  );

  // ------------------------------------------------- port 0 writes, port 1 reads
  for (genvar b = 0; b < FSB; b++) begin : g_bp
    if (!BTB_ON) begin : g_nobtb
      assign rbt[b] = '0;
    end
    for (genvar w = 0; w < (BTB_ON ? 2 : 0); w++) begin : g_btb
      // The macro has 512 rows.  A larger BTB needs several of them, a smaller one leaves rows unused.
      localparam int unsigned NM = (BTB_SETS + 511) / 512;
      logic [NM-1:0][BTB_EW-1:0] d;
      for (genvar m = 0; m < NM; m++) begin : g_m
        lvram_btb u_btb (
            .clk0 (clk),
            .csb0 (~(qbt.wen[b][w] & (32'(qbt.waddr) / 512 == m))),
            .addr0(9'(qbt.waddr)),
            .din0 (qbt.wdata),
            .clk1 (clk),
            .csb1 (~(qbt.ren & (32'(qbt.raddr[b]) / 512 == m))),
            .addr1(9'(qbt.raddr[b])),
            .dout1(d[m])
        );
      end
      if (NM == 1) begin : g_1
        assign rbt[b][w] = d[0];
      end else begin : g_n
        logic [$clog2(NM)-1:0] sel;  // macro of the last read
        always_ff @(posedge clk) if (qbt.ren) sel <= qbt.raddr[b][BTB_IW-1-:$clog2(NM)];
        assign rbt[b][w] = d[sel];
      end
    end
    lvram_bht u_bht (
        .clk0  (clk),
        .csb0  (~qbh.wen[b]),
        .wmask0(qbh.wmask),
        .addr0 (qbh.waddr),
        .din0  (qbh.wdata),
        .clk1  (clk),
        .csb1  (~qbh.ren),
        .addr1 (qbh.raddr[b]),
        .dout1 (rbh[b])
    );
    for (genvar t = 0; t < TG_N; t++) begin : g_tage
      lvram_tage u_tage (
          .clk0 (clk),
          .csb0 (~qtg.wen[b][t]),
          .addr0(qtg.waddr[t]),
          .din0 (qtg.wdata[t]),
          .clk1 (clk),
          .csb1 (~qtg.ren),
          .addr1(qtg.raddr[b][t]),
          .dout1(rtg[b][t])
      );
    end
  end
endmodule
