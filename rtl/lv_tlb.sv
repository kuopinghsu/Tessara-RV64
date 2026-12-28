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
// lv_tlb : fully associative first-level TLB (4K/64K/2M/1G pages), tree-PLRU
//
// N entries and NP lookup ports: the front end has one with 16 entries and one port, the load/store
// unit one with 32 entries and a port for each memory pipeline.  Entries carry the ASID and the
// global bit.
//
// A lookup only hits if the permission check passes too; permission failures are treated as misses
// so that every fault is confirmed by a fresh walk (lv_mmu).
//
// A refill takes two cycles: entries that overlap the new page are searched first, then it is
// written and they are dropped.  So never more than one entry matches, also when software replaces
// pages by a larger one without a fence: the specification allows the old or the new translation
// then, but no mixture.
// ============================================================================
module lv_tlb
  import lv_pkg::*;
#(
    parameter int unsigned N  = 16,
    parameter int unsigned NP = 1    // lookup ports
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    flush,
    // lookup
    input  logic  [   NP-1:0]       lk_v,
    input  logic  [   NP-1:0][26:0] lk_vpn,
    input  logic  [   NP-1:0][ 1:0] lk_acc,
    input  logic  [      1:0]       lk_prv,
    input  logic                    lk_sum,
    input  logic                    lk_mxr,
    input  logic  [ASIDW-1:0]       lk_asid,
    output logic  [   NP-1:0]       lk_hit,
    output logic  [   NP-1:0][27:0] lk_ppn,
    output logic  [   NP-1:0]       lk_nc,    // not cacheable
    // refill
    input  logic                    fill_v,
    input  tlbe_t                   fill
);
  localparam int unsigned W = $clog2(N);
  logic  [N-1:0] val;
  tlbe_t [N-1:0] ent;

  function automatic logic vmatch(input tlbe_t e, input logic [26:0] vpn,
                                  input logic [ASIDW-1:0] asid);
    return (e.g | (e.asid == asid)) & (e.vpn[26:18] == vpn[26:18])
         & ((e.lvl == 2'd2) | (e.vpn[17:9] == vpn[17:9]))
         & ((e.lvl != 2'd0) | ((e.vpn[8:4] == vpn[8:4]) & (e.nap | (e.vpn[3:0] == vpn[3:0]))));
  endfunction

  function automatic logic overlap(input tlbe_t a, input tlbe_t b);
    return (a.g | b.g | (a.asid == b.asid)) & (a.vpn[26:18] == b.vpn[26:18])
         & ((a.lvl == 2'd2) | (b.lvl == 2'd2) | (a.vpn[17:9] == b.vpn[17:9]))
         & ((a.lvl != 2'd0) | (b.lvl != 2'd0) | ((a.vpn[8:4] == b.vpn[8:4]) & (a.nap | b.nap | (a.vpn[3:0] == b.vpn[3:0]))));
  endfunction

  logic [NP-1:0][N-1:0] m;
  logic [N-1:0] fm, fmq;  // entries that overlap the page of the refill
  logic                        fq_v;
  tlbe_t                       fq;
  logic  [NP-1:0][N-1:0][27:0] pp;
  for (genvar p = 0; p < NP; p++) begin : g_pp
    lv_aomux #(
        .N(N),
        .W(28)
    ) u_m (
        .sel(m[p]),
        .d  (pp[p]),
        .y  (lk_ppn[p])
    );
  end
  always_comb begin
    for (int i = 0; i < N; i++) fm[i] = val[i] & overlap(ent[i], fill);
    for (int p = 0; p < NP; p++) begin
      for (int i = 0; i < N; i++) begin
        m[p][i] = val[i] & vmatch(ent[i], lk_vpn[p], lk_asid) &
            perm_ok(ent[i], lk_acc[p], lk_prv, lk_sum, lk_mxr);
        pp[p][i] = {
          ent[i].ppn[27:18],
          (ent[i].lvl == 2'd2) ? lk_vpn[p][17:9] : ent[i].ppn[17:9],
          (ent[i].lvl != 2'd0) ? lk_vpn[p][8:4] : ent[i].ppn[8:4],
          (ent[i].lvl != 2'd0 || ent[i].nap) ? lk_vpn[p][3:0] : ent[i].ppn[3:0]
        };
      end
      lk_hit[p] = |m[p];
      lk_nc[p]  = 1'b0;
      for (int i = 0; i < N; i++) lk_nc[p] |= m[p][i] & ent[i].nc;
    end
  end

  // PLRU
  logic [ N-1:0]        plru;  // node 1..N-1
  logic [NP-1:0]        tv;
  logic [NP-1:0][W-1:0] ti;
  logic [W-1:0] vic, vway, vway_q, fway, fway_n;
  always_comb begin
    logic [W:0] n;
    n = 1;
    for (int l = 0; l < W; l++) n = {n[W-1:0], plru[n[W-1:0]]};
    vic  = n[W-1:0];
    vway = vic;
    for (int i = N - 1; i >= 0; i--) if (!val[i]) vway = W'(i);
    fway_n = vway_q;  // chosen one cycle ahead
    for (int i = 0; i < N; i++) if (fm[i]) fway_n = W'(i);
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) vway_q <= '0;
    else vway_q <= vway;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      val  <= '0;
      plru <= '0;
      tv   <= '0;
      ti   <= '0;
      fq_v <= 1'b0;
    end else begin
      fq_v <= fill_v & ~flush;
      tv   <= lk_v & lk_hit;
      ti   <= '0;
      for (int p = 0; p < NP; p++) for (int i = 0; i < N; i++) if (m[p][i]) ti[p] <= W'(i);
      if (flush) val <= '0;
      else if (fq_v) begin
        // drop everything that overlaps, then install
        for (int i = 0; i < N; i++) if (fmq[i]) val[i] <= 1'b0;
        val[fway] <= 1'b1;
      end
      for (int p = 0; p < NP; p++)
      if (fq_v | tv[p]) begin
        logic [W-1:0] a;
        logic [  W:0] n;
        a = fq_v ? fway : ti[p];
        n = 1;
        for (int l = 0; l < W; l++) begin
          plru[n[W-1:0]] <= ~a[W-1-l];
          n = {n[W-1:0], a[W-1-l]};
        end
      end
    end
  end
  always_ff @(posedge clk) begin
    fq   <= fill;
    fmq  <= fm;
    fway <= fway_n;
    if (fq_v) ent[fway] <= fq;
  end
`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (rst_n) begin
      a_fill :
      assert (!(fill_v && fq_v))
      else $error("refill of the TLB while the one before is written");
      for (int p = 0; p < NP; p++)
      if (lk_v[p])
        a_one :
        assert ($onehot0(m[p]))
        else $error("two entries of the TLB match");
    end
`endif
endmodule
