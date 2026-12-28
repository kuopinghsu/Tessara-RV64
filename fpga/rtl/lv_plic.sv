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
// lv_plic : interrupt controller of the FPGA system, with the registers of the RISC-V PLIC
//
// 31 level-sensitive sources, priorities 0 to 7, context 0 for M mode and 1 for S mode.  For each
// context the waiting and enabled source with the highest priority is selected, of several the one
// with the lowest number; irq rises if its priority is above the threshold.  A source that has been
// claimed is ignored until its number is written back.
//
//     00_0000  priorities, 4 bytes for each source       00_1000  waiting sources
//     00_2000  enable bits, +80 for context 1            20_0000  threshold, +4 claim and complete,
//                                                                 +1000 for context 1
// ============================================================================
module lv_plic (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        acc,   // access to a register, one cycle
    input  logic        we,
    input  logic [25:0] addr,
    input  logic [31:0] wd,
    output logic [31:0] rd,
    input  logic [31:1] src,
    output logic [ 1:0] irq
);
  logic [31:0][2:0] prio;
  logic [1:0][31:0] en;
  logic [1:0][2:0] thr;
  logic [31:0] act, pend;  // claimed and not yet completed; waiting
  assign pend = {src, 1'b0} & ~act;

  // the waiting source with the highest priority, the lowest number of several: a tree of comparisons
  logic [1:0][4:0] best;
  for (genvar c = 0; c < 2; c++) begin : g_c
    logic [5:0][31:0][2:0] p;
    logic [5:0][31:0][4:0] n;
    always_comb begin
      p = '0;
      n = '0;
      for (int i = 0; i < 32; i++) begin
        p[0][i] = prio[i] & {3{pend[i] & en[c][i]}};
        n[0][i] = 5'(i);
      end
      for (int l = 0; l < 5; l++)
        for (int i = 0; i < (16 >> l); i++) begin
          p[l+1][i] = (p[l][2*i+1] > p[l][2*i]) ? p[l][2*i+1] : p[l][2*i];
          n[l+1][i] = (p[l][2*i+1] > p[l][2*i]) ? n[l][2*i+1] : n[l][2*i];
        end
    end
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        irq[c]  <= 1'b0;
        best[c] <= '0;
      end else begin  // the next access comes later than this register
        irq[c]  <= p[5][0] > thr[c];
        best[c] <= (p[5][0] > thr[c]) ? n[5][0] : 5'd0;
      end
  end

  logic is_p, is_e, is_c, c;
  assign is_p = addr[25:7] == '0;
  assign is_e = (addr[25:8] == 18'h20) & (addr[6:2] == '0);
  assign is_c = (addr[25:13] == 13'h100) & (addr[11:3] == '0);
  assign c    = is_e ? addr[7] : addr[12];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      prio <= '0;
      en   <= '0;
      thr  <= '0;
      act  <= '0;
    end else if (acc) begin
      if (we) begin
        if (is_p && addr[6:2] != '0) prio[addr[6:2]] <= wd[2:0];
        if (is_e) en[c] <= {wd[31:1], 1'b0};
        if (is_c && !addr[2]) thr[c] <= wd[2:0];
        if (is_c && addr[2] && wd < 32) act[wd[4:0]] <= 1'b0;
      end else if (is_c && addr[2] && best[c] != '0) act[best[c]] <= 1'b1;
    end
  always_comb begin
    rd = '0;
    if (is_p) rd = 32'(prio[addr[6:2]]);
    if (addr[25:2] == 24'h400) rd = pend;
    if (is_e) rd = en[c];
    if (is_c) rd = addr[2] ? 32'(best[c]) : 32'(thr[c]);
  end
endmodule
