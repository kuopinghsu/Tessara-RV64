// ============================================================================
// Physical register file, flip-flop based, no internal bypass
//
// Wires decide the size of this block.  It is an array of tiles of 16 registers by 16 bits; the select and
// data lines come inverted and every tile drives its own loads, so that no buffer serves cells that stand far
// apart.  Reads and writes are one-hot AND-OR structures.  syn/pnr/array.tcl places the flip-flops as an array.
//
// Simulating these gates takes several times as long as the rest of the core.  Simulation therefore uses a plain
// array with the same behaviour; +define+LV_RF_TILES simulates the tiles and compares them with that array.
// ============================================================================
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
`ifdef LV_RF_TILES
  localparam int unsigned T = N / 16;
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
  for (genvar c = 0; c < 4; c++) begin : g_c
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
    rd = '0;
    for (int r = 0; r < NR; r++)
    for (int c = 0; c < 4; c++) for (int t = 0; t < T; t++) rd[r][c*16+:16] |= y[c][t][r];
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
        for (int j = 0; j < NW; j++) if (w[j].v && w[j].p[IW-1:0] == w[k].p[IW-1:0]) d |= w[j].data;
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
`ifdef LV_RF_TILES
  logic on;  // not at time 0
  initial on = 1'b0;
  always_ff @(posedge clk) on <= 1'b1;
  a_rf :
  assert property (@(posedge clk) !on || rd == m_rd);
`else
  assign rd = m_rd;
`endif
`endif
endmodule
