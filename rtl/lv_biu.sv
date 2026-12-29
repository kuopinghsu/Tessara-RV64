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
// lv_biu : bus interface, the AXI4 master of the core (128-bit data)
//
// Merges instruction fills, data fills, write-backs and uncached accesses onto one port.
//   ID[3:2]: 00 and 11 data cache, 01 instruction cache, 10 uncached;  the rest: given by the source, see axid_d in lv_pkg.sv
//
//   * Reads: the next request waits in a register; uncached accesses go first, then the D-cache,
//     then the I-cache.  A line is a wrapping burst of 4 beats that starts with the one that is
//     needed first
//   * Writes: a line is an incrementing burst of 4 beats from the evict buffers of the D-cache.  An
//     uncached write waits until no line is being written
//   * Uncached accesses are single beats, naturally aligned, up to 8 bytes
//   * Answers are always accepted and go through a register; SLVERR and DECERR become r_err or
//     uc_err
// ============================================================================
module lv_biu
  import lv_pkg::*;
(
    input  logic                   clk,
    input  logic                   rst_n,
    // instruction cache
    input  logic                   i_arv,
    output logic                   i_arr,
    input  logic    [     PAW-1:0] i_ara,
    input  logic    [     FBW-1:0] i_arid,
    output logic                   i_rv,
    output logic    [     FBW-1:0] i_rid,
    // data cache
    input  logic                   d_arv,
    output logic                   d_arr,
    input  logic    [     PAW-1:0] d_ara,
    input  logic    [     MSW-1:0] d_arid,
    output logic                   d_rv,
    output logic    [     MSW-1:0] d_rid,
    input  logic                   d_awv,
    output logic                   d_awr,
    input  logic    [     PAW-1:0] d_awa,
    input  logic    [     EVW-1:0] d_awid,
    input  logic                   d_wv,
    output logic                   d_wr,
    input  logic    [       127:0] d_wd,
    input  logic                   d_wl,
    output logic                   d_bv,
    output logic    [     EVW-1:0] d_bid,
    // shared read data
    output logic    [       127:0] r_data,
    output logic                   r_err,
    output logic                   r_last,
    // uncached
    input  logic                   uc_req,
    input  logic                   uc_we,
    input  logic    [     PAW-1:0] uc_addr,
    input  logic    [         1:0] uc_size,
    input  logic    [        63:0] uc_wdata,
    input  logic    [         7:0] uc_wstrb,
    output logic                   uc_ack,
    output logic                   uc_rsp,
    output logic    [        63:0] uc_rdata,
    output logic                   uc_err,
    output ev_bus_t                ev_bus,
    // AXI4 master
    output logic                   m_arvalid,
    input  logic                   m_arready,
    output logic    [     PAW-1:0] m_araddr,
    output logic    [ AXI_IDW-1:0] m_arid,
    output logic    [         7:0] m_arlen,
    output logic    [         2:0] m_arsize,
    output logic    [         1:0] m_arburst,
    input  logic                   m_rvalid,
    output logic                   m_rready,
    input  logic    [  AXI_DW-1:0] m_rdata,
    input  logic    [ AXI_IDW-1:0] m_rid,
    input  logic    [         1:0] m_rresp,
    input  logic                   m_rlast,
    output logic                   m_awvalid,
    input  logic                   m_awready,
    output logic    [     PAW-1:0] m_awaddr,
    output logic    [ AXI_IDW-1:0] m_awid,
    output logic    [         7:0] m_awlen,
    output logic    [         2:0] m_awsize,
    output logic    [         1:0] m_awburst,
    output logic                   m_wvalid,
    input  logic                   m_wready,
    output logic    [  AXI_DW-1:0] m_wdata,
    output logic    [AXI_DW/8-1:0] m_wstrb,
    output logic                   m_wlast,
    input  logic                   m_bvalid,
    output logic                   m_bready,
    input  logic    [ AXI_IDW-1:0] m_bid,
    input  logic    [         1:0] m_bresp
);
  // ------------------------------------------------------------ read requests
  // a registered request slot keeps the AXI address stable until accepted
  logic               ar_v;
  logic [    PAW-1:0] ar_a;
  logic [AXI_IDW-1:0] ar_i;
  logic               ar_u;
  logic [        1:0] ar_s;
  logic ar_can, uc_rd, uc_wr;
  logic uw_aw, uw_w;  // pending uncached write parts
  logic wown_d;  // write channel owned by a line burst
  assign uc_rd     = uc_req & ~uc_we;
  assign uc_wr     = uc_req & uc_we;
  assign ar_can    = ~ar_v | m_arready;
  assign d_arr     = ar_can & ~uc_rd;
  assign i_arr     = ar_can & ~uc_rd & ~d_arv;
  assign m_arvalid = ar_v;
  assign m_araddr  = ar_a;
  assign m_arid    = ar_i;
  assign m_arlen   = ar_u ? 8'd0 : 8'd3;
  assign m_arsize  = ar_u ? {1'b0, ar_s} : 3'd4;
  assign m_arburst = ar_u ? 2'b01 : 2'b10;  // INCR / WRAP
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ar_v <= 1'b0;
      ar_a <= '0;
      ar_i <= '0;
      ar_u <= 1'b0;
      ar_s <= '0;
    end else if (ar_can) begin
      ar_v <= uc_rd | d_arv | i_arv;
      ar_u <= uc_rd;
      ar_s <= uc_size;
      if (uc_rd) begin
        ar_a <= uc_addr;
        ar_i <= AXI_IDW'({AXID_U, 2'b00});
      end else if (d_arv) begin
        ar_a <= d_ara;
        ar_i <= axid_d(d_arid);
      end else begin
        ar_a <= i_ara;
        ar_i <= AXI_IDW'({AXID_I, 2'(i_arid)});
      end
    end

  // ------------------------------------------------------------ read data
  assign m_rready = 1'b1;
  logic rv_q, rl_q, re_q;
  logic [AXI_IDW-1:0] ri_q;
  logic [127:0] rd_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rv_q <= 1'b0;
      rl_q <= 1'b0;
      re_q <= 1'b0;
      ri_q <= '0;
    end else begin
      rv_q <= m_rvalid;
      rl_q <= m_rlast;
      re_q <= m_rresp[1];
      ri_q <= m_rid;
    end
  always_ff @(posedge clk) rd_q <= m_rdata;
  assign r_data = rd_q;
  assign r_err  = re_q;
  assign r_last = rl_q;
  assign d_rv   = rv_q & axid_is_d(ri_q);
  assign d_rid  = axid_dn(ri_q);
  assign i_rv   = rv_q & (ri_q[3:2] == AXID_I);
  assign i_rid  = ri_q[FBW-1:0];

  // ------------------------------------------------------------ writes
  logic           uhi_q;
  logic [PAW-1:0] uc_addr_q;
  logic [    1:0] uc_size_q;
  logic [   63:0] uc_wd_q;
  logic [    7:0] uc_wm_q;
  // registered address slot, as for reads; the write data may be on the bus one cycle before it
  logic aw_v, aw_u, aw_can;
  logic [    PAW-1:0] aw_a;
  logic [AXI_IDW-1:0] aw_i;
  logic [        1:0] aw_s;
  assign aw_can    = ~aw_v | m_awready;
  assign m_awvalid = aw_v;
  assign m_awaddr  = aw_a;
  assign m_awid    = aw_i;
  assign m_awlen   = aw_u ? 8'd0 : 8'd3;
  assign m_awsize  = aw_u ? {1'b0, aw_s} : 3'd4;
  assign m_awburst = 2'b01;
  assign d_awr     = aw_can & ~uw_aw & ~uw_w;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      aw_v <= 1'b0;
      aw_u <= 1'b0;
      aw_a <= '0;
      aw_i <= '0;
      aw_s <= '0;
    end else if (aw_can) begin
      aw_v <= uw_aw | (d_awv & ~uw_w);
      aw_u <= uw_aw;
      aw_s <= uc_size_q;
      aw_a <= uw_aw ? uc_addr_q : d_awa;
      aw_i <= uw_aw ? AXI_IDW'({AXID_U, 2'b00}) : axid_d(MSW'(d_awid));
    end
  assign m_wvalid = d_wv | uw_w;
  assign m_wdata  = d_wv ? d_wd : {2{uc_wd_q}};
  assign m_wstrb  = d_wv ? '1 : uhi_q ? {uc_wm_q, 8'd0} : {8'd0, uc_wm_q};
  assign m_wlast  = d_wv ? d_wl : 1'b1;
  assign d_wr     = m_wready;
  assign m_bready = 1'b1;
  logic bv_q, be_q;
  logic [AXI_IDW-1:0] bi_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      bv_q <= 1'b0;
      be_q <= 1'b0;
      bi_q <= '0;
    end else begin
      bv_q <= m_bvalid;
      be_q <= m_bresp[1];
      bi_q <= m_bid;
    end
  assign d_bv  = bv_q & axid_is_d(bi_q);
  assign d_bid = bi_q[EVW-1:0];

  logic uc_rhi;
  // an uncached write waits until no line burst is using the write channel
  assign uc_ack = (uc_rd & ar_can) | (uc_wr & ~uw_aw & ~uw_w & ~d_wv & ~d_awv);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      uw_aw <= 1'b0;
      uw_w <= 1'b0;
      uc_addr_q <= '0;
      uc_size_q <= '0;
      uc_wd_q <= '0;
      uc_wm_q <= '0;
      uhi_q <= 1'b0;
      uc_rhi <= 1'b0;
    end else begin
      if (uw_aw & aw_can) uw_aw <= 1'b0;
      if (uw_w & ~d_wv & m_wready) uw_w <= 1'b0;
      if (uc_ack) begin
        if (uc_we) begin
          uw_aw <= 1'b1;
          uw_w  <= 1'b1;
        end
        uc_addr_q <= uc_addr;
        uc_size_q <= uc_size;
        uc_wd_q <= uc_wdata;
        uc_wm_q <= uc_wstrb;
        uhi_q <= uc_addr[3];
        uc_rhi <= uc_addr[3];
      end
    end
  assign uc_rsp   = (rv_q & (ri_q[3:2] == AXID_U)) | (bv_q & (bi_q[3:2] == AXID_U));
  assign uc_rdata = uc_rhi ? rd_q[127:64] : rd_q[63:0];
  assign uc_err   = (rv_q & (ri_q[3:2] == AXID_U)) ? re_q : be_q;
  assign wown_d   = d_wv;

  // ------------------------------------------------------------ performance
  localparam int unsigned RNW = $clog2(BUS_RD_N + 1);
  logic [RNW-1:0] rd_n;  // reads whose address is on the bus and whose last beat has not been taken
  logic rd_go, wr_go, w_wait;
  assign rd_go = ar_v & m_arready;
  assign wr_go = aw_v & m_awready;
  assign w_wait = (aw_v & ~m_awready) | (m_wvalid & ~m_wready & ~aw_v & ~uw_aw);  // data may come before their request
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rd_n   <= '0;
      ev_bus <= '0;
    end else begin
      rd_n <= rd_n + RNW'(rd_go) - RNW'(rv_q & rl_q);
      ev_bus <= '{
          rd_n: rd_n,
          rd_i: rd_go & (ar_i[3:2] == AXID_I),
          rd_d: rd_go & axid_is_d(ar_i),
          rd_u: rd_go & ar_u,
          rbeat: rv_q,
          ar_wait: ar_v & ~m_arready,
          wr_d: wr_go & ~aw_u,
          wr_u: wr_go & aw_u,
          wbeat: m_wvalid & m_wready,
          w_wait: w_wait
      };
    end
  wire unused = &{1'b0, wown_d};
endmodule
