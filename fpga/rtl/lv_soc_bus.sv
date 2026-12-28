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
// lv_soc_bus : connects the AXI port of the core with main memory, boot memory and devices
//
// Bursts are not interleaved.  The order between slaves needs no care: the core has at most one
// transfer with a given ID.
//
// The debugger or the program can reset the core while transfers are under way, but the DDR4
// controller cannot forget them.  So this module is not reset with the core.  While run is low it
// takes nothing new, drops the answers, and finishes the write bursts itself with beats that write
// no byte.  When idle rises, the core can start again.
// ============================================================================
module lv_soc_bus
  import lv_soc_pkg::*;
(
    input  logic              clk,
    input  logic              rst_n,  // power-on reset
    input  logic              run,    // low: the core is in reset
    output logic              idle,   // no transfer is under way
    input  axi_req_t          m_req,
    output axi_rsp_t          m_rsp,
    output axi_req_t [NS-1:0] s_req,
    input  axi_rsp_t [NS-1:0] s_rsp
);
  // ------------------------------------------------------------ addresses: one register each
  logic ar_v, aw_v, ar_go, aw_go, ar_in, aw_in;
  ax_t ar_q, aw_q;
  logic [1:0] ar_s, aw_s;
  logic [3:0] rcnt, bcnt;  // reads and writes under way
  logic r_end, b_end;
  logic wq_full;

  assign ar_go = ar_v & s_rsp[ar_s].arready;
  assign aw_go = aw_v & s_rsp[aw_s].awready;
  assign m_rsp.arready = run & (~ar_v | ar_go) & (rcnt != '1);
  assign m_rsp.awready = run & (~aw_v | aw_go) & (bcnt != '1) & ~wq_full;
  assign ar_in = m_req.arvalid & m_rsp.arready;
  assign aw_in = m_req.awvalid & m_rsp.awready;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ar_v <= 1'b0;
      aw_v <= 1'b0;
      rcnt <= '0;
      bcnt <= '0;
    end else begin
      ar_v <= ar_in | (ar_v & ~ar_go);
      aw_v <= aw_in | (aw_v & ~aw_go);
      rcnt <= rcnt + 4'(ar_in) - 4'(r_end);
      bcnt <= bcnt + 4'(aw_in) - 4'(b_end);
    end
  always_ff @(posedge clk) begin
    if (ar_in) begin
      ar_q <= m_req.ar;
      ar_s <= slave_of(m_req.ar.addr);
    end
    if (aw_in) begin
      aw_q <= m_req.aw;
      aw_s <= slave_of(m_req.aw.addr);
    end
  end
  assign idle = (rcnt == '0) & (bcnt == '0);

  // ------------------------------------------------------------ write data, in the order of the addresses
  logic [3:0][1:0] wq_s;
  logic [3:0][7:0] wq_len;
  logic [2:0] wq_w, wq_r;
  logic wq_v, w_v, w_go;
  logic [1:0] w_s;
  logic [7:0] beat;
  w_t w_d;
  assign wq_v    = wq_w != wq_r;
  assign wq_full = (wq_w - wq_r) == 3'd4;
  assign w_s     = wq_s[wq_r[1:0]];
  assign w_v     = wq_v & (m_req.wvalid | ~run);
  assign w_go    = w_v & s_rsp[w_s].wready;
  assign m_rsp.wready = run & wq_v & s_rsp[w_s].wready;
  always_comb begin
    w_d = m_req.w;
    if (!run) w_d = '{data: '0, strb: '0, last: beat == wq_len[wq_r[1:0]]};
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wq_w <= '0;
      wq_r <= '0;
      beat <= '0;
    end else begin
      if (aw_in) wq_w <= wq_w + 3'd1;
      if (w_go) begin
        beat <= beat + 8'd1;
        if (beat == wq_len[wq_r[1:0]]) begin
          beat <= '0;
          wq_r <= wq_r + 3'd1;
        end
      end
    end
  always_ff @(posedge clk)
    if (aw_in) begin
      wq_s[wq_w[1:0]]   <= slave_of(m_req.aw.addr);
      wq_len[wq_w[1:0]] <= m_req.aw.len;
    end

  // ------------------------------------------------------------ answers: the core takes them in every cycle
  logic r_lock, r_v, b_v;
  logic [1:0] r_s, r_sq, b_s;
  always_comb begin
    r_s = r_sq;
    if (!r_lock) begin
      r_s = S_DDR;
      if (s_rsp[S_BOOT].rvalid) r_s = S_BOOT;
      if (s_rsp[S_IO].rvalid) r_s = S_IO;
    end
    b_s = S_DDR;
    if (s_rsp[S_BOOT].bvalid) b_s = S_BOOT;
    if (s_rsp[S_IO].bvalid) b_s = S_IO;
  end
  assign r_v   = s_rsp[r_s].rvalid;
  assign b_v   = s_rsp[b_s].bvalid;
  assign r_end = r_v & s_rsp[r_s].r.last;
  assign b_end = b_v;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      r_lock <= 1'b0;
      r_sq   <= S_DDR;
    end else if (r_v) begin
      r_lock <= ~s_rsp[r_s].r.last;
      r_sq   <= r_s;
    end
  assign m_rsp.rvalid = r_v & run;
  assign m_rsp.r      = s_rsp[r_s].r;
  assign m_rsp.bvalid = b_v & run;
  assign m_rsp.b      = s_rsp[b_s].b;

  always_comb
    for (int i = 0; i < NS; i++)
      s_req[i] = '{
          arvalid: ar_v & (ar_s == 2'(i)),
          ar: ar_q,
          rready: r_s == 2'(i),
          awvalid: aw_v & (aw_s == 2'(i)),
          aw: aw_q,
          wvalid: w_v & (w_s == 2'(i)),
          w: w_d,
          bready: b_s == 2'(i)
      };

`ifndef SYNTHESIS
  a_ready :
  assert property (@(posedge clk) disable iff (!rst_n || !run) (m_req.rready & m_req.bready))
  else $error("the core did not take an answer");
  a_last :
  assert property (@(posedge clk) disable iff (!rst_n) w_go |-> w_d.last == (beat == wq_len[wq_r[1:0]]))
  else $error("wlast does not match awlen");
`endif
endmodule
