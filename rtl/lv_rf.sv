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
// lv_rf.sv : physical register files, without a bypass inside
//
//   lv_rf       N registers of 64 bits with NR read and NW write ports; with Z = 1 register 0 is
//               always zero.  lv_core has one for integers and one for floating-point numbers
//   lv_rf_tile  16 registers by 16 bits, made of flip-flops
//   lv_rf_ram   the same function as lv_rf made of LUT RAM, for an FPGA (`LV_RF_LUTRAM = 1): a bank
//               for every pair of a write and a read port, and a table with the bank of the newest
//               value
//   lv_lutram   one bank of it
//
// A value that is written in a cycle can be read in the next one; the bypass of lv_core (lv_byp)
// delivers it until then.
//
// Wires decide the size of this block.  It is an array of tiles of 16 registers by 16 bits; the
// select and data lines come inverted and every tile drives its own loads, so that no buffer serves
// cells that stand far apart.  Reads and writes are one-hot AND-OR structures.  syn/platforms/nangate45/pnr/array.tcl
// places the flip-flops as an array.
//
// Simulating these gates takes several times as long as the rest of the core.  Simulation therefore
// uses a plain array with the same behaviour; +define+LV_RF_TILES simulates the tiles and compares
// them with that array.
// ============================================================================
`ifndef LV_RF_LUTRAM
`define LV_RF_LUTRAM 0
`endif
`ifdef SYNTHESIS
`define LV_RF_TILES
`endif
module lv_rf_tile #(
    parameter int unsigned R  = 16,  // registers
    parameter int unsigned B  = 16,  // bits
    parameter int unsigned NR = 8,
    parameter int unsigned NW = 5
) (
    input  logic                 clk,
    input  logic [NR-1:0][R-1:0] rs_n,  // read select, one-hot, active low
    input  logic [NW-1:0][R-1:0] we_n,  // write enable, active low
    input  logic [NW-1:0][B-1:0] wd_n,  // write data, inverted
    output logic [NR-1:0][B-1:0] y,     // zero if no register of this tile is selected
    output logic [ R-1:0][B-1:0] q
);
  logic [NR-1:0][R-1:0] rs;
  logic [NW-1:0][R-1:0] we;
  logic [NW-1:0][B-1:0] wd;
  lv_inv #(
      .W(NR * R)
  ) u_rs (
      .a(rs_n),
      .y(rs)
  );
  lv_inv #(
      .W(NW * R)
  ) u_we (
      .a(we_n),
      .y(we)
  );
  lv_inv #(
      .W(NW * B)
  ) u_wd (
      .a(wd_n),
      .y(wd)
  );
  for (genvar r = 0; r < NR; r++) begin : g_r
    lv_aomux #(
        .N(R),
        .W(B)
    ) u_r (
        .sel(rs[r]),
        .d  (q),
        .y  (y[r])
    );
  end
  for (genvar i = 0; i < R; i++) begin : g_w
    logic [ NW:0]        s;  // at most one port has a given register (a_w1 in lv_core.sv)
    logic [ NW:0][B-1:0] d;
    logic [B-1:0]        n;
    always_comb begin
      for (int k = 0; k < NW; k++) begin
        s[k] = we[k][i];
        d[k] = wd[k];
      end
      s[NW] = ~(|s[NW-1:0]);
      d[NW] = q[i];  // without a write the register keeps its value
    end
    lv_aomux #(
        .N(NW + 1),
        .W(B)
    ) u_d (
        .sel(s),
        .d,
        .y  (n)
    );
    always_ff @(posedge clk) q[i] <= n;
  end
`ifdef VERILATOR
  initial q = '0;
`endif
endmodule

// One write port, one read port in the same cycle
module lv_lutram #(
    parameter int unsigned N = 64,
    parameter int unsigned W = 64
) (
    input  logic                 clk,
    input  logic                 we,
    input  logic [$clog2(N)-1:0] wa,
    input  logic [        W-1:0] wd,
    input  logic [$clog2(N)-1:0] ra,
    output logic [        W-1:0] rd
);
  (* ram_style = "distributed" *) logic [W-1:0] m[0:N-1];
  always_ff @(posedge clk) if (we) m[wa] <= wd;
  assign rd = m[ra];
  initial for (int i = 0; i < N; i++) m[i] = '0;
endmodule

// Every write port has its own bank for every read port, and a small table remembers which bank has the newest value
// of a register.
module lv_rf_ram
  import lv_pkg::*;
#(
    parameter int unsigned N  = 96,
    parameter int unsigned NR = 7,
    parameter int unsigned NW = 4,
    parameter bit          Z  = 1'b1
) (
    input  logic                    clk,
    input  logic  [NR-1:0][PRW-1:0] ra,
    output logic  [NR-1:0][   63:0] rd,
    input  wbus_t [NW-1:0]          w
);
  localparam int unsigned IW = $clog2(N), KW = (NW > 1) ? $clog2(NW) : 1;
  logic [N-1:0][KW-1:0] last;  // bank with the newest value; before the first write all banks have zeros
  always_ff @(posedge clk)
    for (int i = 0; i < N; i++) begin
      logic [KW-1:0] s;
      logic any;
      s   = '0;
      any = 1'b0;
      for (int k = 0; k < NW; k++)
      if (w[k].v && w[k].p[IW-1:0] == IW'(i)) begin  // at most one port has a given register (a_w1 in lv_core.sv)
        s   = KW'(k);
        any = 1'b1;
      end
      if (any) last[i] <= s;
    end
  for (genvar r = 0; r < NR; r++) begin : g_r
    logic [NW-1:0][63:0] b;
    logic [KW-1:0] s;
    logic [IW-1:0] a;
    assign a = ra[r][IW-1:0];
    assign s = last[a];
    for (genvar k = 0; k < NW; k++) begin : g_k
      lv_lutram #(
          .N(N),
          .W(64)
      ) u_m (
          .clk,
          .we(w[k].v),
          .wa(w[k].p[IW-1:0]),
          .wd(w[k].data),
          .ra(a),
          .rd(b[k])
      );
    end
    always_comb begin
      rd[r] = '0;
      for (int k = 0; k < NW; k++) if (s == KW'(k) && !(Z && a == '0)) rd[r] |= b[k];
    end
  end
endmodule

module lv_rf
  import lv_pkg::*;
#(
    parameter int unsigned N  = 96,   // multiple of 16
    parameter int unsigned NR = 7,
    parameter int unsigned NW = 4,
    parameter bit          Z  = 1'b1  // register 0 reads as zero
) (
    input  logic                    clk,
    input  logic  [NR-1:0][PRW-1:0] ra,
    output logic  [NR-1:0][   63:0] rd,
    input  wbus_t [NW-1:0]          w
);
  localparam int unsigned IW = $clog2(N);
  localparam bit RAM = (`LV_RF_LUTRAM) != 0;
  logic [NR-1:0][63:0] rd_ram;
  if (RAM) begin : g_ram
    lv_rf_ram #(
        .N (N),
        .NR(NR),
        .NW(NW),
        .Z (Z)
    ) u_ram (
        .clk,
        .ra,
        .rd(rd_ram),
        .w
    );
  end else begin : g_ff
    assign rd_ram = '0;
  end
`ifdef LV_RF_TILES
  localparam int unsigned T = N / 16;
  localparam int NC = RAM ? 0 : 4;  // columns of tiles; syn/platforms/nangate45/pnr/array.tcl knows the names g_c and g_t
  logic [ T-1:0][NR-1:0][  15:0]       rs_n;
  logic [ T-1:0][NW-1:0][  15:0]       we_n;
  logic [NW-1:0][   3:0][  15:0]       wd_n;
  logic [   3:0][ T-1:0][NR-1:0][15:0] y;
  logic [ N-1:0][  63:0]               q;
  always_comb
    for (int i = 0; i < N; i++) begin
      for (int r = 0; r < NR; r++) rs_n[i/16][r][i%16] = (ra[r][IW-1:0] != IW'(i)) | (Z && i == 0);
      for (int k = 0; k < NW; k++) we_n[i/16][k][i%16] = ~(w[k].v & (w[k].p[IW-1:0] == IW'(i)));
    end
  always_comb for (int k = 0; k < NW; k++) wd_n[k] = ~w[k].data;
  for (genvar c = 0; c < NC; c++) begin : g_c
    logic [NW-1:0][15:0] wc_n;
    for (genvar k = 0; k < NW; k++) begin : g_k
      assign wc_n[k] = wd_n[k][c];
    end
    for (genvar t = 0; t < T; t++) begin : g_t
      logic [15:0][15:0] tq;
      lv_rf_tile #(
          .NR(NR),
          .NW(NW)
      ) u_t (
          .clk,
          .rs_n(rs_n[t]),
          .we_n(we_n[t]),
          .wd_n(wc_n),
          .y   (y[c][t]),
          .q   (tq)
      );
      for (genvar i = 0; i < 16; i++) begin : g_q
        assign q[t*16+i][c*16+:16] = tq[i];
      end
    end
  end
  always_comb begin
    rd = rd_ram;
    for (int r = 0; r < NR; r++)
    for (int c = 0; c < NC; c++) for (int t = 0; t < T; t++) rd[r][c*16+:16] |= y[c][t][r];
  end
`endif
`ifndef SYNTHESIS
  logic [63:0] mem[0:N-1]  /* verilator public_flat_rd */;  // also read by the commit trace
  logic [NR-1:0][63:0] m_rd;
`ifdef LV_RF_TILES
  // Two writes to a register, impossible after the reset (a_w1 in lv_core.sv), join their bits in the tiles.  At the first
  // clock edge the write ports still have random values: the array must start with the same ones.
  always_ff @(posedge clk)
    for (int k = 0; k < NW; k++)
      if (w[k].v) begin
        logic [63:0] d;
        d = '0;
        for (int j = 0; j < NW; j++)
        if (w[j].v && w[j].p[IW-1:0] == w[k].p[IW-1:0]) d = (RAM ? '0 : d) | w[j].data;
        mem[w[k].p[IW-1:0]] <= d;
      end
`else
  always_ff @(posedge clk)
    for (int k = 0; k < NW; k++)
      if (w[k].v) mem[w[k].p[IW-1:0]] <= w[k].data;
`endif
  always_comb
    for (int r = 0; r < NR; r++)
      m_rd[r] = ((Z && ra[r][IW-1:0] == '0) || int'(ra[r][IW-1:0]) >= N) ? '0 : mem[ra[r][IW-1:0]];     // before the first instruction the number can be too large
  initial for (int i = 0; i < N; i++) mem[i] = '0;
  logic on;  // not at time 0
  initial on = 1'b0;
  always @(posedge clk) on <= 1'b1;
`ifndef LV_RF_TILES
  assign rd = RAM ? rd_ram : m_rd;
`endif
  // The RAM may return anything for a register that does not exist, only possible before the reset
  logic [NR-1:0] bad;
  always_comb
    for (int r = 0; r < NR; r++) bad[r] = rd[r] != m_rd[r] && !(RAM && int'(ra[r][IW-1:0]) >= N);
  a_rf :
  assert property (@(posedge clk) !on || bad == '0);
`endif
endmodule
