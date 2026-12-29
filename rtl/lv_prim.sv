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
// lv_prim.sv : small building blocks that the other modules share (combinational, except lv_dup and lv_ev_ser)
//
// Arithmetic with logarithmic depth
//   lv_lzc       number of leading zeros
//   lv_csa_tree  3:2 compressors that reduce R operands to a sum and a carry word
//   lv_mul_csa   unsigned product as sum and carry word: radix-4 Booth digits and the compressors,
//                or the plain product for the DSP slices of an FPGA (`LV_MUL_DSP = 1)
//
// Multiplexers with one-hot selects
//   lv_aomux     AND-OR multiplexer
//   lv_f0mux     address of the next fetch for one group of memories
//   lv_byp       operand of an instruction: register file, or a result that is not written yet
//   lv_late      the last gates of lv_byp, for the results that arrive last
//
// Copies and buffers
//   lv_dup       copy of a register for readers far away from the others
//   lv_inv       inverters in front of a group of loads that will stand together
//
// Performance monitoring
//   lv_ev_ser    counts events that happen together one after the other
//
// Some of them are modules only because synthesis maps every module alone: it can neither merge the
// copies again nor move a late signal deeper into the logic.
// ============================================================================

// Leading zero count.  n is 0..W-1; z is set (and n is all ones in the padded
// width) if the input is zero.
module lv_lzc #(
    parameter  int unsigned W = 64,
    localparam int unsigned L = $clog2(W)
) (
    input  logic [W-1:0] a,
    output logic [L-1:0] n,
    output logic         z
);
  localparam int unsigned N = 1 << L;
  logic [N-1:0] x;
  assign x = N'(a) << (N - W);
  // binary tree in heap order: node 1 is the root, node k has the children 2k+1
  // (more significant half) and 2k; the leaves are N..2N-1
  always_comb begin
    logic [2*N-1:0]        v;
    logic [2*N-1:0][L-1:0] c;
    v = '0;
    c = '0;
    for (int k = 0; k < N; k++) v[N+k] = x[k];
    for (int l = 0; l < L; l++)
    for (int k = (N >> (l + 1)); k < (N >> l); k++) begin
      v[k] = v[2*k+1] | v[2*k];
      c[k] = v[2*k+1] ? c[2*k+1] : (c[2*k] | (L'(1) << l));
    end
    n = c[1];
    z = ~v[1];
  end
endmodule

// AND-OR multiplexer with one-hot select.  Written as one reduction per bit, because a loop
// of 'y |= ...' becomes a chain with one gate per input in synthesis.
module lv_aomux #(
    parameter int unsigned N = 4,
    parameter int unsigned W = 8
) (
    input  logic [N-1:0]        sel,
    input  logic [N-1:0][W-1:0] d,
    output logic [W-1:0]        y
);
  always_comb
    for (int b = 0; b < W; b++) begin
      logic [N-1:0] t;
      for (int i = 0; i < N; i++) t[i] = sel[i] & d[i][b];
      y[b] = |t;
    end
endmodule

// Selection of the next fetch address for one group of memories.  The prediction (fix) is late and the groups stand far apart: each
// has a selection of its own, which synthesis maps alone and the placement can move to its group.  d: candidates in the order of f0_sel
// in lv_frontend.  An access of the memories' owner (own, early) comes first.
module lv_f0mux #(
    parameter int unsigned N = 3,  // signals that fix the prediction of F1, one-hot or none
    parameter int unsigned W = 8
) (
    input  logic                own,
    input  logic [W-1:0]        o,
    input  logic                rdv,  // redirect
    input  logic                ok,   // fix counts
    input  logic                go,   // F1 goes on
    input  logic [N-1:0]        fix,
    input  logic [N+2:0][W-1:0] d,
    output logic [W-1:0]        y
);
  logic e;
  logic [N+2:0] s;
  assign e = ~rdv & ~own;
  assign s = {rdv & ~own, fix & {N{ok & e}}, {2{e & ~(|(fix &{N{ok}}))}} & {go, ~go}};
  always_comb
    for (int b = 0; b < W; b++) begin
      logic [N+3:0] t;
      for (int i = 0; i < N + 3; i++) t[i] = s[i] & d[i][b];
      t[N+3] = own & o[b];
      y[b]   = |t;
    end
endmodule

// A copy of a register for readers far away from the others.  A module of its own is mapped alone, so synthesis cannot merge
// the copies again.
module lv_dup #(
    parameter int unsigned W = 1
) (
    input logic clk,
    input logic rst_n,
    input logic [W-1:0] d,
    output logic [W-1:0] q
);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) q <= '0;
    else q <= d;
endmodule

// Inverters that stay where they are: a module of its own is mapped alone, so synthesis cannot merge them.  Used to
// drive a group of loads that will stand together.
module lv_inv #(
    parameter int unsigned W = 8
) (
    input  logic [W-1:0] a,
    output logic [W-1:0] y
);
  assign y = ~a;
endmodule

// Events that can happen several times in a cycle, for a counter that adds one at a time: ev is set for the first one in the same
// cycle, the others wait in q and follow in the next cycles.  W: bits of q.  More than it can hold are lost.
module lv_ev_ser #(
    parameter int unsigned N = 2,
    parameter int unsigned W = 4
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic [N-1:0] x,
    output logic         ev
);
  logic [W-1:0] q;
  logic [  W:0] n;
  assign ev = (|x) | (|q);
  assign n  = (W + 1)'(q) + (W + 1)'($countones(x)) - (W + 1)'(ev);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) q <= '0;
    else q <= n[W] ? '1 : n[W-1:0];
endmodule

// Last gates of the operand bypass: the results of this cycle (d, one-hot select) are late, all other
// sources are already combined in e, which is zero when one of d is selected.  A module of its own, so
// that synthesis cannot move the late data further in.
module lv_late #(
    parameter int unsigned N = 5,
    parameter int unsigned W = 64
) (
    input  logic [N-1:0]        sel,
    input  logic [N-1:0][W-1:0] d,
    input  logic [W-1:0]        e,
    output logic [W-1:0]        y
);
  always_comb
    for (int b = 0; b < W; b++) begin
      logic [N:0] t;
      for (int i = 0; i < N; i++) t[i] = sel[i] & d[i][b];
      t[N] = e[b];
      y[b] = |t;
    end
endmodule

// Operand of an instruction: result of this cycle (x), write-back register (w), register file or,
// with ov, the value od.
module lv_byp
  import lv_pkg::*;
#(
    parameter int unsigned NX = 5,
    parameter int unsigned NW = 5
) (
    input  logic  [PRW-1:0] p,
    input  logic  [   63:0] rfd,
    input  logic            ov,
    input  logic  [   63:0] od,
    input  wbus_t [ NX-1:0] x,
    input  wbus_t [ NW-1:0] w,
    output logic  [   63:0] y
);
  logic [NX-1:0]       sx;
  logic [NW-1:0]       sw;
  logic [NX-1:0][63:0] xd;
  logic [NW+1:0]       es;
  logic [NW+1:0][63:0] ed;
  logic [  63:0]       e;
  always_comb begin
    for (int k = 0; k < NX; k++) begin
      sx[k] = x[k].v & (x[k].p == p) & ~ov;
      xd[k] = x[k].data;
    end
    for (int k = 0; k < NW; k++) begin
      sw[k] = w[k].v & (w[k].p == p);
      ed[k] = w[k].data;
      es[k] = sw[k] & ~(|sx) & ~ov;
    end
    es[NW]   = ~(|sw) & ~(|sx) & ~ov;
    ed[NW]   = rfd;
    es[NW+1] = ov;
    ed[NW+1] = od;
  end
  lv_aomux #(
      .N(NW + 2),
      .W(64)
  ) u_e (
      .sel(es),
      .d  (ed),
      .y  (e)
  );
  lv_late #(
      .N(NX),
      .W(64)
  ) u_l (
      .sel(sx),
      .d  (xd),
      .e,
      .y
  );
endmodule

// Row of 3:2 compressors reducing R operands to two, recursively.
module lv_csa_tree #(
    parameter int unsigned R = 3,
    parameter int unsigned W = 8
) (
    input  logic [R-1:0][W-1:0] x,
    output logic [W-1:0]        s,
    c
);
  if (R == 1) begin : g_1
    assign s = x[0];
    assign c = '0;
  end else if (R == 2) begin : g_2
    assign s = x[0];
    assign c = x[1];
  end else begin : g_n
    localparam int unsigned T = R / 3;
    localparam int unsigned Q = 2 * T + (R - 3 * T);
    logic [Q-1:0][W-1:0] y;
    for (genvar i = 0; i < T; i++) begin : g_t
      assign y[2*i] = x[3*i] ^ x[3*i+1] ^ x[3*i+2];
      assign y[2*i+1] = {
        (x[3*i][W-2:0] & x[3*i+1][W-2:0]) | (x[3*i][W-2:0] & x[3*i+2][W-2:0])
                         | (x[3*i+1][W-2:0] & x[3*i+2][W-2:0]),
        1'b0
      };
    end
    for (genvar i = 3 * T; i < R; i++) begin : g_r
      assign y[2*T+i-3*T] = x[i];
    end
    lv_csa_tree #(
        .R(Q),
        .W(W)
    ) u_n (
        .x(y),
        .s,
        .c
    );
  end
endmodule

// Unsigned P x P multiplier with a redundant result: a * b = s + c mod 2**W.
// Radix-4 Booth recoding; the sign of every row is replaced by its complement
// and a constant.  LV_MUL_DSP=1: made of DSP slices instead.
`ifndef LV_MUL_DSP
`define LV_MUL_DSP 0
`endif
module lv_mul_csa #(
    parameter int unsigned P = 53,
    parameter int unsigned W = 2 * P
) (
    input  logic [P-1:0] a,
    b,
    output logic [W-1:0] s,
    c
);
  if (`LV_MUL_DSP != 0) begin : g_dsp
    // For an FPGA: the plain product, which goes into DSP slices.
    assign s = W'(a) * W'(b);
    assign c = '0;
  end else begin : g_booth
    localparam int unsigned R = P / 2 + 1;
    logic [2*R:0] bx;
    assign bx = (2 * R + 1)'({1'b0, b, 1'b0});
    logic [R+1:0][W-1:0] x;
    logic [R-1:0]        ng;
    for (genvar i = 0; i < R; i++) begin : g_r
      logic one, two;
      logic [  P:0] m;
      logic [P+1:0] p;  // |digit| * a, inverted if negative, sign
      assign one   = bx[2*i+1] ^ bx[2*i];
      assign two   = (bx[2*i+2] ^ bx[2*i+1]) & ~one;
      assign ng[i] = bx[2*i+2];
      assign m     = ({(P + 1) {one}} & {1'b0, a}) | ({(P + 1) {two}} & {a, 1'b0});
      assign p     = {~ng[i], m ^ {(P + 1) {ng[i]}}};
      assign x[i]  = W'(p) << (2 * i);
    end
    always_comb begin
      logic [W-1:0] k;
      x[R] = '0;
      k = '0;
      for (int i = 0; i < R; i++) begin
        if (2 * i < W) x[R][2*i] = ng[i];
        if (2 * i + P + 1 < W) k = k - (W'(1) << (2 * i + P + 1));
      end
      x[R+1] = k;
    end
    lv_csa_tree #(
        .R(R + 2),
        .W(W)
    ) u_t (
        .x,
        .s,
        .c
    );
  end
endmodule
