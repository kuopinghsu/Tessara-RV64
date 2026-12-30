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
// lvram_model.sv : simulation models of the OpenRAM macros in lv_top, with the same pins
//
// Like the macros they take the inputs with the rising clock edge and work after the falling one.
// With the next rising edge the read data are lost: from then on dout is the inverse of what was
// read, until the next read.  Contents are random after power-up; reading and writing one word in
// the same cycle is an error.
// ============================================================================

// W: bits, D: words, G: bits per write mask
module lvram_1rw_model #(parameter int unsigned D = 64, W = 128, G = W) (
  input  logic                 clk, csb, web,
  input  logic [W/G-1:0]       wmask,
  input  logic [$clog2(D)-1:0] addr,
  input  logic [W-1:0]         din,
  output logic [W-1:0]         dout
);
  logic [W-1:0]         mem [0:D-1];
  logic                 rd, wr, live;
  logic [W/G-1:0]       m;
  logic [$clog2(D)-1:0] a;
  logic [W-1:0]         q;
  always @(posedge clk or negedge clk)
    if (clk) begin
      rd <= ~csb & web; wr <= ~csb & ~web; m <= wmask; a <= addr; q <= din;
      if (live) dout <= ~dout;
      live <= 1'b0;
    end else begin
      if (rd) begin dout <= mem[a]; live <= 1'b1; end
      if (wr) for (int i = 0; i < W/G; i++) if (m[i]) mem[a][i*G +: G] <= q[i*G +: G];
    end
  initial begin
    live = 1'b0;
    for (int i = 0; i < D; i++) for (int b = 0; b < W; b++) mem[i][b] = 1'($urandom);
  end
endmodule

// port 0 writes, port 1 reads
module lvram_1r1w_model #(parameter int unsigned D = 512, W = 16, G = W) (
  input  logic                 clk0, csb0,
  input  logic [W/G-1:0]       wmask0,
  input  logic [$clog2(D)-1:0] addr0,
  input  logic [W-1:0]         din0,
  input  logic                 clk1, csb1,
  input  logic [$clog2(D)-1:0] addr1,
  output logic [W-1:0]         dout1
);
  logic [W-1:0]         mem [0:D-1];
  logic                 rd, wr, live;
  logic [W/G-1:0]       m;
  logic [$clog2(D)-1:0] wa, ra;
  logic [W-1:0]         q;
  always @(posedge clk0 or negedge clk0)
    if (clk0) begin wr <= ~csb0; m <= wmask0; wa <= addr0; q <= din0; end
    else if (wr) for (int i = 0; i < W/G; i++) if (m[i]) mem[wa][i*G +: G] <= q[i*G +: G];
  always @(posedge clk1 or negedge clk1)
    if (clk1) begin
      rd <= ~csb1; ra <= addr1;
      if (live) dout1 <= ~dout1;
      live <= 1'b0;
      assert (csb0 || csb1 || addr0 != addr1) else $error("SRAM read/write collision");
    end else if (rd) begin dout1 <= mem[ra]; live <= 1'b1; end
  initial begin
    live = 1'b0;
    for (int i = 0; i < D; i++) for (int b = 0; b < W; b++) mem[i][b] = 1'($urandom);
  end
endmodule

// ------------------------------------------------- the macros of syn/memory/openram/macros.py
module lvram_ic_tag (input logic clk0, csb0, web0, input logic [7:0] wmask0, input logic [5:0] addr0, input logic [223:0] din0, output logic [223:0] dout0);
  lvram_1rw_model #(.D(64), .W(224), .G(28)) u (.clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule
module lvram_dc_tag (input logic clk0, csb0, web0, input logic [3:0] wmask0, input logic [5:0] addr0, input logic [79:0] din0, output logic [79:0] dout0);
  lvram_1rw_model #(.D(64), .W(80), .G(20)) u (.clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule
module lvram_dc_dat (input logic clk0, csb0, web0, input logic [15:0] wmask0, input logic [7:0] addr0, input logic [127:0] din0, output logic [127:0] dout0);
  lvram_1rw_model #(.D(256), .W(128), .G(8)) u (.clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule
module lvram_stlb (input logic clk0, csb0, web0, input logic [3:0] wmask0, input logic [6:0] addr0, input logic [279:0] din0, output logic [279:0] dout0);
  lvram_1rw_model #(.D(128), .W(280), .G(70)) u (.clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule
module lvram_btb (input logic clk0, csb0, input logic [8:0] addr0, input logic [58:0] din0, input logic clk1, csb1, input logic [8:0] addr1, output logic [58:0] dout1);
  lvram_1r1w_model #(.D(512), .W(59)) u (.clk0, .csb0, .wmask0(1'b1), .addr0, .din0, .clk1, .csb1, .addr1, .dout1);
endmodule
module lvram_bht (input logic clk0, csb0, input logic [3:0] wmask0, input logic [10:0] addr0, input logic [7:0] din0, input logic clk1, csb1, input logic [10:0] addr1, output logic [7:0] dout1);
  lvram_1r1w_model #(.D(2048), .W(8), .G(2)) u (.clk0, .csb0, .wmask0, .addr0, .din0, .clk1, .csb1, .addr1, .dout1);
endmodule
module lvram_tage (input logic clk0, csb0, input logic [8:0] addr0, input logic [15:0] din0, input logic clk1, csb1, input logic [8:0] addr1, output logic [15:0] dout1);
  lvram_1r1w_model #(.D(512), .W(16)) u (.clk0, .csb0, .wmask0(1'b1), .addr0, .din0, .clk1, .csb1, .addr1, .dout1);
endmodule
