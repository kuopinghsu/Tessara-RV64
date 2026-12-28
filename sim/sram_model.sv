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
// sram_model.sv : behavioural models of the SRAM macros connected to the sram_* ports of lv_core
//
// They promise no more than the contract in lv_pkg: contents are random after power-up, and read
// data are there for one cycle only; from then on the output is inverted in every cycle.  A core
// that relied on friendlier behaviour would fail the lockstep comparison.  A read that collides
// with a write of the same word is reported as an error.
// ============================================================================

// +define+LV_SRAM_INIT=1'b0: the same start for every build, to compare cycle counts
`ifndef LV_SRAM_INIT
 `define LV_SRAM_INIT 1'($urandom)
`endif

// one read/write port
module sram_1rw #(
  parameter int unsigned DEPTH = 256,
  parameter int unsigned WIDTH = 64,
  parameter int unsigned GRAN  = 8                 // bits per write enable
) (
  input  logic                       clk,
  input  logic                       en,
  input  logic                       we,
  input  logic [WIDTH/GRAN-1:0]      wmask,
  input  logic [$clog2(DEPTH)-1:0]   addr,
  input  logic [WIDTH-1:0]           wdata,
  output logic [WIDTH-1:0]           rdata
);
  logic [WIDTH-1:0] mem [0:DEPTH-1];
  always_ff @(posedge clk) begin
    if (en & we)
      for (int i = 0; i < WIDTH/GRAN; i++)
        if (wmask[i]) mem[addr][i*GRAN +: GRAN] <= wdata[i*GRAN +: GRAN];
    rdata <= (en & ~we) ? mem[addr] : ~rdata;
  end
  initial for (int i = 0; i < DEPTH; i++) for (int b = 0; b < WIDTH; b++) mem[i][b] = `LV_SRAM_INIT;
endmodule

// one read port, one write port
module sram_1r1w #(
  parameter int unsigned DEPTH = 256,
  parameter int unsigned WIDTH = 64,
  parameter int unsigned GRAN  = 8
) (
  input  logic                       clk,
  input  logic                       ren,
  input  logic [$clog2(DEPTH)-1:0]   raddr,
  output logic [WIDTH-1:0]           rdata,
  input  logic                       wen,
  input  logic [WIDTH/GRAN-1:0]      wmask,
  input  logic [$clog2(DEPTH)-1:0]   waddr,
  input  logic [WIDTH-1:0]           wdata
);
  logic [WIDTH-1:0] mem [0:DEPTH-1];
  always_ff @(posedge clk) begin
    rdata <= ren ? mem[raddr] : ~rdata;
    assert (!(ren === 1'b1 && wen === 1'b1 && waddr == raddr)) else $error("SRAM read/write collision");
    if (wen)
      for (int i = 0; i < WIDTH/GRAN; i++)
        if (wmask[i]) mem[waddr][i*GRAN +: GRAN] <= wdata[i*GRAN +: GRAN];
  end
  initial for (int i = 0; i < DEPTH; i++) for (int b = 0; b < WIDTH; b++) mem[i][b] = `LV_SRAM_INIT;
endmodule
