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
// lv_soc_load : loads and starts programs from outside, through a JTAG to AXI bridge
//
// The port is AXI with 64 bits.  Addresses from 8000_0000 on are the main memory.  It can only be
// written, and only while the core is held in reset; otherwise the write gives an error.  So the
// caches never have an older copy of what is loaded.  The others are registers of 64 bits:
//
//     00  bit 0 hold: keeps the core in reset.  Read: bit 1 the memory can be written, bit 2 DDR4
//         is ready, bit 3 the program has ended, bit 4 with an error
//     08  start address, 0: none.  The boot program goes there instead of waiting for a program,
//         and clears this register
//     10  second argument of the program (a1), for example the address of a device tree
//     18  start and 20 length of a region that the boot program fills with zeros first
//     1000 to 1FFF  console: every beat takes one character the program has written to the UART,
//                   bit 8: there was one
// ============================================================================
module lv_soc_load
  import lv_soc_pkg::*;
(
    input  logic              clk,
    input  logic              rst_n,        // power-on reset
    // from the bridge
    input  ld_req_t           ld_req,
    output ld_rsp_t           ld_rsp,
    // to the main memory
    input  logic              own,          // the core is in reset and the bus idle
    output axi_req_t          ddr_req,
    input  axi_rsp_t          ddr_rsp,
    // system
    output logic              hold,
    output logic [3:0][63:0]  start,        // registers 08 to 20
    input  logic              start_clr,
    input  logic              ddr_ready,
    input  logic              off,
    input  logic              fail,
    input  logic              con_v,        // the program writes a character
    input  logic [7:0]        con_d
);
  // ------------------------------------------------------------ writes
  typedef enum logic [2:0] {
    W_IDLE,
    W_REG,
    W_WAIT,  // for the bus
    W_ADDR,
    W_DATA,
    W_RESP,  // of the memory
    W_DONE
  } wst_e;
  wst_e ws;
  logic [31:0] wa;
  logic [7:0] wl;
  logic werr, half;  // half: this beat is the upper one of 16 bytes
  logic [63:0] lo_d;
  logic [7:0] lo_s;
  logic w_in;
  assign ld_rsp.awready = ws == W_IDLE;
  // a beat for the lower half waits here for the upper one; the last one goes at once
  assign ld_rsp.wready = (ws == W_REG) | ((ws == W_DATA) & ((~half & ~ld_req.wlast) | ddr_rsp.wready));
  assign ld_rsp.bvalid = ws == W_DONE;
  assign ld_rsp.bresp  = {2{werr}};
  assign w_in = ld_req.wvalid & ld_rsp.wready;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ws    <= W_IDLE;
      wa    <= '0;
      wl    <= '0;
      werr  <= 1'b0;
      half  <= 1'b0;
      lo_d  <= '0;
      lo_s  <= '0;
      hold  <= 1'b0;
      start <= '0;
    end else begin
      if (start_clr) start[0] <= '0;
      case (ws)
        W_IDLE:
        if (ld_req.awvalid) begin
          wa   <= ld_req.awaddr;
          wl   <= ld_req.awlen;
          half <= ld_req.awaddr[3];
          lo_s <= '0;
          werr <= ld_req.awaddr[31] & ~(hold & ddr_ready);
          ws   <= (ld_req.awaddr[31] & hold & ddr_ready) ? W_WAIT : W_REG;
        end
        W_REG:  // also takes the data of a write that gives an error
        if (w_in) begin
          wa <= wa + 32'd8;
          if (wa[31:3] == '0) hold <= ld_req.wdata[0];
          if (wa[31:6] == '0 && wa[5:3] >= 3'd1 && wa[5:3] <= 3'd4) start[2'(wa[5:3]-3'd1)] <= ld_req.wdata;
          if (ld_req.wlast) ws <= W_DONE;
        end
        W_WAIT: if (own) ws <= W_ADDR;
        W_ADDR: if (ddr_rsp.awready) ws <= W_DATA;
        W_DATA:
        if (w_in) begin
          half <= ~half;
          lo_d <= ld_req.wdata;
          lo_s <= half ? 8'd0 : ld_req.wstrb;
          if (ld_req.wlast) ws <= W_RESP;
        end
        W_RESP:
        if (ddr_rsp.bvalid) begin
          werr <= ddr_rsp.b.resp[1];
          ws   <= W_DONE;
        end
        default: if (ld_req.bready) ws <= W_IDLE;
      endcase
    end
  always_comb begin
    ddr_req = '0;
    ddr_req.awvalid = ws == W_ADDR;
    ddr_req.aw = '{addr: AW'({wa[31:4], 4'd0}), id: '0, len: 8'((9'(wl) + 9'(wa[3])) >> 1), size: 3'd4, burst: 2'b01};
    ddr_req.wvalid = (ws == W_DATA) & ld_req.wvalid & (half | ld_req.wlast);
    ddr_req.w.data = half ? {ld_req.wdata, lo_d} : {64'd0, ld_req.wdata};
    ddr_req.w.strb = half ? {ld_req.wstrb, lo_s} : {8'd0, ld_req.wstrb};
    ddr_req.w.last = ld_req.wlast;
    ddr_req.bready = ws == W_RESP;
  end

  // ------------------------------------------------------------ console: when it is full, the newest characters are lost
  logic [7:0] cm[0:4095];
  logic [12:0] cw, cr;
  logic [7:0] cq;
  logic c_v, c_pop, c_push;
  assign c_v    = cw != cr;
  assign c_push = con_v & ((cw - cr) != 13'd4096);
  always_ff @(posedge clk) begin
    if (c_push) cm[cw[11:0]] <= con_d;
    cq <= cm[cr[11:0]];
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cw <= '0;
      cr <= '0;
    end else begin
      if (c_push) cw <= cw + 13'd1;
      if (hold) cr <= cw;  // a new program starts with an empty one
      else if (c_pop) cr <= cr + 13'd1;
    end

  // ------------------------------------------------------------ reads, a beat every third cycle
  typedef enum logic [1:0] {
    R_IDLE,
    R_MEM,
    R_REG,
    R_OUT
  } rst_e;
  rst_e rs;
  logic [31:0] ra;
  logic [7:0] rl;
  logic [63:0] rd;
  logic is_con;
  assign is_con = ra[31:12] == 20'd1;
  assign c_pop  = (rs == R_REG) & is_con & c_v;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rs <= R_IDLE;
      ra <= '0;
      rl <= '0;
      rd <= '0;
    end else
      case (rs)
        R_IDLE:
        if (ld_req.arvalid) begin
          ra <= ld_req.araddr;
          rl <= ld_req.arlen;
          rs <= R_MEM;
        end
        R_MEM: rs <= R_REG;  // cq gets the oldest character
        R_REG: begin
          rs <= R_OUT;
          rd <= '0;
          if (is_con) rd <= 64'({c_v, cq});
          else if (ra[31:3] == '0) rd <= 64'({fail, off, ddr_ready, own, hold});
          else if (ra[31:6] == '0 && ra[5:3] >= 3'd1 && ra[5:3] <= 3'd4) rd <= start[2'(ra[5:3]-3'd1)];
        end
        default:
        if (ld_req.rready) begin
          ra <= ra + 32'd8;
          rl <= rl - 8'd1;
          rs <= (rl == '0) ? R_IDLE : R_MEM;
        end
      endcase
  assign ld_rsp.arready = rs == R_IDLE;
  assign ld_rsp.rvalid  = rs == R_OUT;
  assign ld_rsp.rdata   = rd;
  assign ld_rsp.rresp   = {2{ra[31]}};
  assign ld_rsp.rlast   = rl == '0;
endmodule
