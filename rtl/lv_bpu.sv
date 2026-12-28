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
// lv_bpu.sv : branch prediction unit
//
// Predicts for every fetch the first taken branch in it, and with that the address of the next
// fetch.
//
//   * BTB with two ways, two branches per 16-byte block; `LV_BTB_N entries, 1024 unless the fetch
//     is 32 bytes wide; can be left out
//   * with a fetch of 32 bytes all SRAM tables have a second bank: each 16-byte block is predicted
//     as before, and the first taken branch in program order ends the fetch
//   * TAGE direction predictor: 8192 bimodal counters and four tagged tables that are indexed with
//     8, 18, 36 and 64 bits of global history
//   * return address stack with pointer + top-of-stack repair
//   * next-block table: 64 entries in flip-flops with the last prediction for a block
//
// The tables are read with the next fetch address (F0), the SRAMs deliver in F1 into registers, and
// the prediction is made in F2.  By then the block after it is in F1 already.  The next-block table
// has chosen it, so that a taken branch costs nothing when the table is right, and one cycle when
// F2 has to correct it (f2_fix).  The rows of the tagged tables use the history at the entry of the
// block before, so the prediction loop does not have to go through the history hash.  The branch
// just before is not lost: the tags are compared with the full history.
//
// Training: resolved conditional branches train the direction tables (trn).  The BTB learns taken
// branches that were predicted wrong and jumps that it did not know, and forgets an entry that
// points into the middle of an instruction (upd).  After reset it is cleared row by row.
//
//   lv_wrbuf  queue for the writes of one table: a table must not read and write the same row in
//             one cycle
//   lv_bpu    everything else
//
// sim/bpmodel.cpp is a fast model of the direction predictor and the BTB.
// ============================================================================

// Two pending writes of a table.  They wait while the row being read could be the same.  That is
// known late, so a finished write leaves the queue one cycle later (done).
module lv_wrbuf #(
    parameter int unsigned AW = 9,
    parameter int unsigned DW = 8
) (
    input  logic          clk,
    rst_n,
    input  logic          push,   // lost if both entries are in use
    output logic          full,
    input  logic [AW-1:0] paddr,
    input  logic [DW-1:0] pdata,
    input  logic          go,     // written in this cycle
    output logic          v,      // wants to write
    output logic [AW-1:0] addr,
    output logic [DW-1:0] data
);
  logic v0, v1, pop;
  assign v    = v0 & ~pop;
  assign full = v0 & v1 & ~pop;
  logic [AW-1:0] a1;
  logic [DW-1:0] d1;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) pop <= 1'b0;
    else pop <= go;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      v0   <= 1'b0;
      v1   <= 1'b0;
      addr <= '0;
      data <= '0;
      a1   <= '0;
      d1   <= '0;
    end else if (~v0 | pop) begin
      v0   <= v1 | push;
      v1   <= v1 & push;
      addr <= v1 ? a1 : paddr;
      data <= v1 ? d1 : pdata;
      a1   <= paddr;
      d1   <= pdata;
    end else if (~v1) begin
      v1 <= push;
      a1 <= paddr;
      d1 <= pdata;
    end
endmodule

module lv_bpu
  import lv_pkg::*;
#(
    localparam int unsigned NT = 2 * FSB
) (
    input logic clk,
    input logic rst_n,
    // F0: address of the next fetch, one-hot: redirect, correction of F2 (branch t = 2*bank + way, no
    // branch), fetch after the one in F1, the one in F1 again
    input logic f0_fire,
    input logic [NT+3:0] f0_sel,
    input vpc_t [NT+3:0] f0_cand,  // candidates for the next address, as in f0_sel
    input vpc_t f0_pc,
    input redirect_t rd,
    // F1
    input vpc_t f1_pc,
    input vpc_t f1_pcb,  // a copy of it for the comparison with the targets
    input logic f1_nopred,
    input logic f1_go,  // block goes to F2 if neither the prediction nor a redirect stops it
    input logic f1_adv,  // block goes to F2
    output vpc_t f1_npc,  // next block according to the next-block table
    // F2
    input vpc_t f2_pc,
    input vpc_t f2_pcb,  // a copy of it for the comparison with the tags
    input logic f2_replay,  // the block goes back to F1
    input logic f2_ok,  // f2_fix counts
    input logic f2_done,  // the block leaves F2: update RAS
    output logic [NT:0] f2_sel,           // successor of the block, one-hot: branch t (bit t+1), next block (bit 0)
    output logic [NT:0] f2_fix,  // ... if it is not the one that has been fetched
    output vpc_t [NT-1:0] f2_tgt,
    output vpc_t f2_seq,
    output logic f2_two,  // there is a second block of 16 bytes
    output logic [NT-1:0][PSW-1:0] f2_off,  // positions of the last halfwords of the branches
    output bpmeta_t f2_meta,
    // training
    input bpupd_t upd,  // BTB
    input bptrn_t [NBR-1:0] trn_i,  // direction
    // SRAM macros
    output btb_req_t btb_req,
    input btb_rd_t btb_rd,
    output bht_req_t bht_req,
    input bht_rd_t bht_rd,
    output tage_req_t tage_req,
    input tage_rd_t tage_rd
);
  bptrn_t trn;  // the record that is worked on
  // ------------------------------------------------------------------- BTB
  localparam int unsigned BXW = BTB_IW + FSW;  // {row, bank}
  localparam int unsigned CXW = BHT_IW + FSW;
  localparam int unsigned TXW = TG_IW + FSW;
  function automatic int unsigned bk(input logic b);
    return (FSB == 2) ? 32'(b) : 0;
  endfunction  // bank of an address bit 4
  logic [BXW-1:0] widx;
  assign widx = upd.pc[4+:BXW];
  btbe_t [FSB-1:0][1:0] re;
  logic                 wway;
  btbe_t                we;
  // The way of a branch that has none.  In the row that was written last it is mostly the other one, so that two branches
  // that come one after the other both stay.  But some choices have to be random: with a third branch in the block, even one
  // on the wrong path only, a fixed rule can repeat the same writes in every round of a loop and never keep the two that count.
  // In a short loop the row is read again before the write is done, and the branch misses a second time.  It gets the
  // way of the first write then, and not the other one as well.
  logic  [    6:0]      lfsr;
  logic  [BXW-1:0]      lw_row;  // the last write: {row, bank}, halfword, way
  logic  [    2:0]      lw_off;
  logic                 lw_way;
  assign wway = upd.way_v ? upd.way : (widx != lw_row) ? lfsr[0] :
      lw_way ^ ((upd.pc[3:1] != lw_off) & (lfsr[2] | lfsr[5]));

  // Table writes wait until the block being fetched maps to different rows (three
  // index bits are compared, to keep the F0 address path short).
  // After reset all rows are cleared through the same queue.
  logic tw_v, tw_go, tw_full, tw_q, cl_v;
  // The next address is chosen last: the row is compared with that of every candidate before.
  // So is the permission to write, and the memories get their enable signals from selections of their own (lv_f0mux).
  logic [NT+3:0] tw_ok, cw_ok;  // the pending write may go if candidate i is chosen
  logic [NT+3:0][TG_N-1:0] ww_ok;
  logic [CXW-1:0] cw_row;
  logic tw_all;  // write to all banks
  logic [FSB-1:0] tw_bk, cw_bk;
  always_comb begin
    for (int unsigned b = 0; b < FSB; b++) begin
      tw_bk[b] = tw_all | (bk(tw_idx[0]) == b);
      cw_bk[b] = bk(cw_row[0]) == b;
    end
    for (int i = 0; i < NT + 4; i++) begin
      logic t, w;
      t = 1'b0;
      w = 1'b0;
      for (int unsigned b = 0; b < FSB; b++) begin
        vpc_t c;
        c = bank_pc(f0_cand[i], b);
        t |= tw_bk[b] & (c[4+FSW+:3] == tw_idx[FSW+:3]);
        w |= cw_bk[b] & (c[4+FSW+:3] == cw_row[FSW+:3]);
      end
      tw_ok[i] = tw_v & ~(f0_fire & t);
      cw_ok[i] = cw_v & ~(f0_fire & w);
    end
  end
  logic [NT+3:0][2*FSB:0] tw_c;
  logic [NT+3:0][  FSB:0] cw_c;
  always_comb
    for (int i = 0; i < NT + 4; i++) begin
      tw_c[i][0] = tw_ok[i];
      cw_c[i][0] = cw_ok[i];
      for (int b = 0; b < FSB; b++) begin
        for (int w = 0; w < 2; w++) tw_c[i][1+2*b+w] = tw_ok[i] & tw_bk[b] & tw_way[w];
        cw_c[i][1+b] = cw_ok[i] & cw_bk[b];
      end
    end
  lv_f0mux #(
      .N(NT + 1),
      .W(2 * FSB + 1)
  ) u_twg (
      .own(1'b0),
      .o  ('0),
      .rdv(rd.valid),
      .ok (f2_ok),
      .go (f1_go),
      .fix(f2_fix),
      .d  (tw_c),
      .y  ({btb_req.wen, tw_go})
  );
  lv_f0mux #(
      .N(NT + 1),
      .W(FSB + 1)
  ) u_cwg (
      .own(1'b0),
      .o  ('0),
      .rdv(rd.valid),
      .ok (f2_ok),
      .go (f1_go),
      .fix(f2_fix),
      .d  (cw_c),
      .y  ({bht_req.wen, cw_go})
  );
  logic  [       1:0] tw_way;
  logic  [   BXW-1:0] tw_idx;
  logic  [BTB_IW-1:0] cl_idx;
  btbe_t              tw_e;
  lv_wrbuf #(
      .AW(BXW),
      .DW(BTB_EW + 3)
  ) u_tw (
      .clk,
      .rst_n,
      .push ((upd.valid & BTB_ON) | cl_v),
      .full (tw_full),
      .paddr(cl_v ? BXW'(cl_idx) << FSW : widx),
      .pdata(cl_v ? {3'b111, {BTB_EW{1'b0}}} : {1'b0, wway, ~wway, we}),
      .go   (tw_go),
      .v    (tw_v),
      .addr (tw_idx),
      .data ({tw_all, tw_way, tw_e})
  );
  always_comb begin
    we.v      = ~upd.inval;
    we.tag    = upd.pc[4+BXW+:BTB_TW];
    we.off    = upd.pc[3:1];
    we.ty     = upd.ty;
    we.target = upd.target[VAW-1:1];
  end
  assign btb_req.ren = f0_fire & BTB_ON;
  localparam int unsigned RIW = (BTB_IW > BHT_IW) ? BTB_IW : BHT_IW;
  for (genvar b = 0; b < FSB; b++) begin : g_ra
    logic [NT+3:0][RIW-1:0] c;
    logic [RIW-1:0] y;
    always_comb
      for (int i = 0; i < NT + 4; i++) begin
        vpc_t p;
        p    = bank_pc(f0_cand[i], b);
        c[i] = p[4+FSW+:RIW];
      end
    lv_f0mux #(
        .N(NT + 1),
        .W(RIW)
    ) u_a (
        .own(1'b0),
        .o  ('0),
        .rdv(rd.valid),
        .ok (f2_ok),
        .go (f1_go),
        .fix(f2_fix),
        .d  (c),
        .y  (y)
    );
    assign btb_req.raddr[b] = y[BTB_IW-1:0];
    assign bht_req.raddr[b] = y[BHT_IW-1:0];
  end
  assign btb_req.waddr = tw_idx[FSW+:BTB_IW];
  assign btb_req.wdata = tw_e;
  // outputs of the SRAMs, for the block in F2
  bht_rd_t  ctr;
  tage_rd_t te;
  always_ff @(posedge clk)
    if (f1_go) begin
      re  <= BTB_ON ? btb_rd : '0;
      ctr <= bht_rd;
      te  <= tage_rd;
    end
  logic init;  // the BTB is being cleared: no predictions
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lfsr   <= 7'd1;
      lw_row <= '0;
      lw_off <= '0;
      lw_way <= 1'b0;
      cl_v   <= BTB_ON;
      cl_idx <= '0;
      init   <= BTB_ON;
      tw_q   <= 1'b0;
    end else begin
      if (upd.valid) begin
        lw_row <= widx;
        lw_off <= upd.pc[3:1];
        lw_way <= wway;
        if (!upd.way_v) lfsr <= {lfsr[5:0], lfsr[6] ^ lfsr[5]};
      end
      if (cl_v & ~tw_full) begin
        cl_idx <= cl_idx + 1'b1;
        cl_v   <= ~(&cl_idx);
      end
      tw_q <= tw_v;
      if (~cl_v & ~tw_v & ~tw_q)
        init <= 1'b0;  // the queue shows a gap of one cycle between two writes
    end
  end

  // ------------------------------------------------------- history registers
  logic [GHR_W-1:0] f1_ghr, f2_ghr;  // at the entry of the block
  logic [FSB-1:0][TG_N-1:0][TG_TW-1:0] f2_tf;  // tags expected for the block
  logic [TG_N-1:0][TG_IW-1:0] f1_fx, f2_fx;  // hash of this history, for the rows of the next fetch
  logic [TG_N-1:0][TG_IW-1:0] f1_tfx, f2_tfx;  // ... which the rows of this fetch were made of
  logic [RAS_W-1:0] rptr;
  vpc_t ras[0:RAS_N-1];
  vpc_t rtop;  // ras[rptr], in a register: F2 compares it with the block in F1

  // --------------------------------------------------------- bimodal counters
  logic [3:0] cw_mask;
  logic [1:0] cw_ctr, nctr;
  logic cw_v, cw_go, cw_push;
  lv_wrbuf #(
      .AW(CXW),
      .DW(6)
  ) u_cw (
      .clk,
      .rst_n,
      .push (cw_push),
      .full (),
      .paddr(trn.pc[4+:CXW]),
      .pdata({4'b0001 << trn.pc[3:2], nctr}),
      .go   (cw_go),
      .v    (cw_v),
      .addr (cw_row),
      .data ({cw_mask, cw_ctr})
  );
  assign bht_req.ren   = f0_fire;
  assign bht_req.wmask = cw_mask;
  assign bht_req.waddr = cw_row[FSW+:BHT_IW];
  assign bht_req.wdata = {4{cw_ctr}};

  // ------------------------------------------------------------ tagged tables
  // Rows of the next block.  A block that is fetched again keeps the rows it was given, so
  // that a branch is always looked up in the same place.
  // The successor is chosen last, after the hash of every candidate.
  logic [NT+3:0][TG_N-1:0][TG_IW-1:0]            fx_c;  // candidates, as in f0_sel
  logic [NT+3:0][ FSB-1:0][ TG_N-1:0][TG_IW-1:0] ix_c;
  logic [FSB-1:0][TG_N-1:0][TG_IW-1:0] ix, f1_tix, f2_tix;
  logic [TG_N-1:0][TG_IW-1:0] nfx;
  logic [TG_N-1:0][  TXW-1:0] ww_row;  // {row, bank} of the pending writes
  logic [TG_N-1:0] ww_v, ww_go;
  always_comb begin
    for (int unsigned t = 0; t < TG_N; t++) begin
      f1_fx[t]   = tg_fidx(t, f1_ghr);
      fx_c[0][t] = f1_tfx[t];
      fx_c[1][t] = f1_fx[t];
      for (int i = 2; i < NT + 3; i++) fx_c[i][t] = f2_fx[t];
      fx_c[NT+3][t] = rd.same ? rd.tfx[t] : tg_fidx(t, rd.ghr_v ? rd.ghr_pre : f1_ghr);
    end
    for (int i = 1; i < NT + 4; i++)
    for (int unsigned b = 0; b < FSB; b++)
    for (int t = 0; t < TG_N; t++) ix_c[i][b][t] = tg_row(bank_pc(f0_cand[i], b), fx_c[i][t]);
    ix_c[0] = f1_tix;
  end
  for (genvar b = 0; b < FSB; b++) begin : g_ix
    logic [NT+3:0][TG_N-1:0][TG_IW-1:0] c;
    always_comb for (int i = 0; i < NT + 4; i++) c[i] = ix_c[i][b];
    lv_f0mux #(
        .N(NT + 1),
        .W(TG_N * TG_IW)
    ) u_a (
        .own(1'b0),
        .o  ('0),
        .rdv(rd.valid),
        .ok (f2_ok),
        .go (f1_go),
        .fix(f2_fix),
        .d  (c),
        .y  (ix[b])
    );
  end
  lv_aomux #(
      .N(NT + 4),
      .W(TG_N * TG_IW)
  ) u_fx (
      .sel(f0_sel),
      .d  (fx_c),
      .y  (nfx)
  );
  always_comb
    for (int i = 0; i < NT + 4; i++)
      for (int t = 0; t < TG_N; t++)
        ww_ok[i][t] =
            ww_v[t] & ~(f0_fire & (ix_c[i][bk(ww_row[t][0])][t][2:0] == ww_row[t][FSW+:3]));

  // --------------------------------------------------------- next-block table
  // Written with every prediction of F2.  A block without a taken branch only takes an entry away the second
  // time, so that the end of a loop does not cost the next run of it.
  typedef struct packed {
    logic             twice;   // two blocks without a taken branch in a row take the entry away
    logic [NB_TW-1:0] tag;
    logic [PSW-1:0]   off;
    logic             ret;
    logic [NB_LW-1:0] target;  // low part; the rest is that of the block
  } nbe_t;
  logic [NB_N-1:0] nb_v;
  nbe_t            nb   [0:NB_N-1];
  nbe_t ne, nu;
  logic ne_hit, f2_ntk;  // the table predicted a taken branch
  logic [  PSW-1:0] f2_noff;
  vpc_t             ne_tgt;
  logic [GHR_W-1:0] f1_nghr;
  // The index has a register of its own, inverted so that synthesis keeps it apart from f1_pc: the table is a heavy load,
  // and f1_pc has to be quick at the comparison with the targets of F2.
  logic [NB_W-1:0] f1_nx, f1_ix;
  assign f1_ix = ~f1_nx;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) f1_nx <= '1;
    else f1_nx <= (rd.valid | ~f2_replay) ? ~f0_pc[4+:NB_W] : ~f2_pc[4+:NB_W];
`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (rst_n)
      a_index :
      assert (f1_ix == f1_pc[4+:NB_W])
      else $error("index of the next-block table");
`endif
  assign ne = nb[f1_ix];
  assign ne_hit = nb_v[f1_ix] & (ne.tag == f1_pc[4+NB_W +: NB_TW]) & (ne.off >= PSW'(f1_pc[3:1])) & ~f1_nopred & ~init;
  assign ne_tgt = ne.ret ? rtop : {f1_pc[VAW-1:NB_LW+1], ne.target, 1'b0};
  assign f1_npc = ne_hit ? ne_tgt : fetch_seq(f1_pc);
  assign f1_nghr = ne_hit ? hist_tk(f1_ghr, fetch_pos(f1_pc, ne.off), ne_tgt) : f1_ghr;

  // -------------------------------------------------------------------- F2
  logic [FSB-1:0][TG_N-1:0] tm;  // tag match
  logic [FSB-1:0][TG_N-1:0] tuse;  // ... and confident enough to be used
  logic signed [3:0] ua;  // >= 0: new entries predict worse than the next shorter history
  logic f2_ua;  // its sign when the block came to F2: the prediction must not change while it waits
  always_comb
    for (int b = 0; b < FSB; b++)
      for (int t = 0; t < TG_N; t++) begin
        tm[b][t]   = te[b][t].tag == f2_tf[b][t];
        tuse[b][t] = te[b][t].u | f2_ua | ((te[b][t].ctr != 3'd3) & (te[b][t].ctr != 3'd4));
      end

  logic [FSB-1:0] fst, bv, first1;  // bank with the first 16 bytes; bank with bytes of this fetch
  logic [FSB-1:0][1:0] hit, take;
  logic [NT-1:0] same;
  logic taken, f2_np, eq_ret;
  brty_e          f2_ty;
  vpc_t  [NT-1:0] brpc;
  vpc_t f2_ret, f2_brpc;
  logic [  PSW-1:0]            f2_soff;  // position of the branch that ends the fetch
  logic [     NT:0][GHR_W-1:0] gc;
  logic [GHR_W-1:0]            f2_nghr;
  assign f2_seq = fetch_seq(f2_pc);
  assign f2_two = (FSB == 2) & ~(&f2_pc[5:4]);
  assign eq_ret = f1_pcb == rtop;
  always_comb begin
    for (int unsigned b = 0; b < FSB; b++) begin
      vpc_t p, pb;
      p      = bank_pc(f2_pc, b);
      pb     = bank_pc(f2_pcb, b);
      fst[b] = bk(f2_pc[4]) == b;
      bv[b]  = fst[b] | f2_two;
      for (int w = 0; w < 2; w++) begin
        logic [TG_N-1:0] tv, td;
        logic dir;
        hit[b][w] = re[b][w].v & (re[b][w].tag == pb[4+BXW+:BTB_TW]) &
            ((bk(f2_pcb[4]) != b) | (re[b][w].off >= f2_pcb[3:1])) & ~f2_np & bv[b];
        for (int t = 0; t < TG_N; t++)
        tv[t] = tm[b][t] & tuse[b][t] & (te[b][t].slot == re[b][w].off);
        for (int t = 0; t < TG_N; t++) begin  // the longest history wins
          td[t] = tv[t] & te[b][t].ctr[2];
          for (int u = t + 1; u < TG_N; u++) td[t] &= ~tv[u];
        end
        dir = (|td) | (~(|tv) & ctr[b][re[b][w].off[2:1]][1]);
        take[b][w] = hit[b][w] & ((re[b][w].ty != BT_COND) | dir);
        f2_tgt[2*b+w] = (re[b][w].ty == BT_RET) ? rtop : {re[b][w].target, 1'b0};
        f2_off[2*b+w] = PSW'({~fst[b], re[b][w].off});
        brpc[2*b+w] = {p[VAW-1:4], re[b][w].off, 1'b0};
        // The block in F1 is the successor of this one.  It is right if the table chose the same branch and target.
        same[2*b+w]    = f2_ntk & (f2_noff == f2_off[2*b+w]) & ((re[b][w].ty == BT_RET) ? eq_ret : (f1_pcb == {re[b][w].target, 1'b0}));
        gc[2*b+w+1] = hist_tk(f2_ghr, brpc[2*b+w], f2_tgt[2*b+w]);
      end
      first1[b] = re[b][1].off < re[b][0].off;
    end
    gc[0] = f2_ghr;
    taken = |take;
    f2_sel = '0;
    f2_ty = BT_COND;
    f2_brpc = '0;
    f2_soff = '0;
    f2_sel[0] = ~taken;
    f2_meta.target = '0;
    for (int b = 0; b < FSB; b++)
    for (int w = 0; w < 2; w++) begin
      f2_sel[2*b+w+1] = take[b][w] & ~(take[b][1-w] & (first1[b] ^ (w == 1))) & (fst[b] | ~(|take[FSB-1-b]));
      f2_ty = brty_e'(f2_ty | ({2{f2_sel[2*b+w+1]}} & re[b][w].ty));
      f2_brpc |= {VAW{f2_sel[2*b+w+1]}} & brpc[2*b+w];
      f2_soff |= {PSW{f2_sel[2*b+w+1]}} & f2_off[2*b+w];
      f2_meta.target |= {VAW{f2_sel[2*b+w+1]}} & f2_tgt[2*b+w];
    end
    f2_fix          = f2_sel & {~same, f2_ntk};
    f2_ret          = f2_brpc + 40'd2;
    f2_meta.taken   = taken;
    f2_meta.ghr     = f2_ghr;
    f2_meta.tfx     = f2_tfx;
    f2_meta.ras_ptr = rptr;
    f2_meta.ras_top = rtop;
    for (int k = 0; k < FSB; k++) begin  // in program order
      int unsigned b;
      b                    = bk(f2_pc[4] ^ (k == 1));
      f2_meta.s[k].tm      = tm[b];
      f2_meta.s[k].te      = te[b];
      f2_meta.s[k].ctr     = ctr[b];
      f2_meta.s[k].btb_hit = hit[b];
      for (int w = 0; w < 2; w++) f2_meta.s[k].btb_off[w] = re[b][w].off;
    end
  end
  lv_aomux #(
      .N(NT + 1),
      .W(GHR_W)
  ) u_nghr (
      .sel(f2_sel),
      .d  (gc),
      .y  (f2_nghr)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f1_ghr <= '0;
      f2_ghr <= '0;
      f2_tf <= '0;
      f2_fx <= '0;
      f1_tix <= '0;
      f2_tix <= '0;
      f1_tfx <= '0;
      f2_tfx <= '0;
      rptr <= '0;
      rtop <= '0;
      f2_np <= 1'b0;
      f2_ntk <= 1'b0;
      f2_noff <= '0;
      f2_ua <= 1'b0;
      for (int i = 0; i < RAS_N; i++) ras[i] <= '0;
    end else begin
      // ---- F1
      f1_tix <= ix;
      f1_tfx <= nfx;
      if (rd.valid) begin
        if (rd.ghr_v) f1_ghr <= rd.ghr;
      end else if (f2_replay) begin
        f1_ghr <= f2_ghr;
        f1_tix <= f2_tix;
        f1_tfx <= f2_tfx;
      end else if (|f0_sel[NT+2:2]) f1_ghr <= f2_nghr;
      else if (f1_adv) f1_ghr <= f1_nghr;
      // ---- F2
      if (f1_go) begin
        f2_ghr  <= f1_ghr;
        f2_tix  <= f1_tix;
        f2_tfx  <= f1_tfx;
        f2_fx   <= f1_fx;
        f2_np   <= f1_nopred | init;
        f2_ntk  <= ne_hit;
        f2_noff <= ne.off;
        f2_ua   <= ua[3];
        for (int unsigned b = 0; b < FSB; b++) begin
          vpc_t p;
          p = bank_pc(f1_pc, b);
          for (int unsigned t = 0; t < TG_N; t++) f2_tf[b][t] <= p[4+:TG_TW] ^ tg_ftag(t, f1_ghr);
        end
      end
      // ---- return addresses
      if (rd.valid) begin
        if (rd.ras_v) rptr <= rd.ras_ptr;
        if (rd.ras_v && rd.ras_top_v) ras[rd.ras_ptr] <= rd.ras_top;
        if (rd.ras_v) rtop <= rd.ras_top_v ? rd.ras_top : ras[rd.ras_ptr];
      end else if (f2_done && taken) begin
        if (f2_ty == BT_CALL) begin
          rptr <= rptr + 1'b1;
          ras[rptr+1'b1] <= f2_ret;
          rtop <= f2_ret;
        end else if (f2_ty == BT_RET) begin
          rptr <= rptr - 1'b1;
          rtop <= ras[rptr-1'b1];
        end
      end
    end
  end

`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (rst_n)
      a_rtop :
      assert (rtop == ras[rptr])
      else $error("top of the return address stack");
`endif

  // ---- the next-block table is written one cycle after F2
  logic nu_v, nu_tk, nu_hit;
  logic [NB_W-1:0] nu_ix;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      nb_v <= '0;
      nu_v <= 1'b0;
      nu_tk <= 1'b0;
      nu_hit <= 1'b0;
      nu_ix <= '0;
      nu <= '0;
    end else begin
      nu_v <= f2_done & ~rd.valid & ~f2_np;
      nu_tk <= taken;
      nu_hit <= f2_ntk;
      nu_ix <= f2_pc[4+:NB_W];
      nu <= '{
          twice:
          (
          f2_ty == BT_RET
          ) | (
          f2_meta.target[VAW-1:NB_LW+1] == f2_pc[VAW-1:NB_LW+1]
          ),  // it can be stored
          tag: f2_pc[4+NB_W+:NB_TW],
          off: f2_soff,
          ret: f2_ty == BT_RET,
          target: f2_meta.target[NB_LW:1]
      };
      if (nu_v & nu_tk & nu.twice) nb_v[nu_ix] <= 1'b1;
      else if (nu_v & nu_hit & (nu_tk | ~nb[nu_ix].twice)) nb_v[nu_ix] <= 1'b0;
    end
  always_ff @(posedge clk)
    if (nu_v & nu_tk & nu.twice) nb[nu_ix] <= nu;
    else if (nu_v & nu_hit) nb[nu_ix].twice <= 1'b0;

  // ---------------------------------------------------------------- training
  // The provider (longest matching history) is trained.  If it was wrong, an entry of a
  // longer history is allocated.
  // With two branch units the records wait in a queue; one is lost if there is no room.
  if (NBR == 1) begin : g_t1
    assign trn = trn_i[0];
  end else begin : g_t2
    bptrn_t [3:0] tq;
    logic [1:0] twp, trp;
    logic [2:0] tcn;
    logic a, c;  // first and second port write
    assign a = trn_i[0].valid & (tcn < 3'd4);
    assign c = trn_i[NBR-1].valid & (tcn + 3'(a) < 3'd4);
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        twp <= '0;
        trp <= '0;
        tcn <= '0;
      end else begin
        twp <= twp + 2'(a) + 2'(c);
        trp <= trp + 2'(tcn != 0);
        tcn <= tcn + 3'(a) + 3'(c) - 3'(tcn != 0);
      end
    always_ff @(posedge clk) begin
      if (a) tq[twp] <= trn_i[0];
      if (c)
        tq[2'(twp+2'(a))] <= trn_i[NBR-1];  // the outer cast: sv2v would let the sum grow beyond 3
    end
    always_comb begin
      trn = tq[trp];
      trn.valid = tcn != 0;
    end
  end
  logic [TG_N-1:0] wv, cand;
  tge_t [TG_N-1:0] wd;
  logic [1:0] skipc, failc;  // allocation: vary the table; force after failures
  logic al_try, al_fail, ua_inc, ua_dec;
  always_comb begin
    logic p_v, p_pred, p_weak, a_v, a_pred, done;
    logic [2:0] first;
    p_v = 1'b0;
    p_weak = 1'b0;
    a_v = 1'b0;
    a_pred = trn.ctr[1];
    p_pred = trn.ctr[1];
    first = '0;
    for (int t = 0; t < TG_N; t++)
    if (trn.th[t]) begin
      a_v = p_v;
      a_pred = p_pred;
      p_v = 1'b1;
      p_pred = trn.tc[t][2];
      p_weak = ~trn.tu[t] & ((trn.tc[t] == 3'd3) | (trn.tc[t] == 3'd4));
      first = 3'(t) + 3'd1;
    end
    // counters
    nctr = trn.taken ? ((trn.ctr == 2'd3) ? 2'd3 : trn.ctr + 2'd1) : ((trn.ctr == 2'd0) ? 2'd0 : trn.ctr - 2'd1);
    cw_push = trn.valid & (~p_v | (p_weak & ~a_v)) & (nctr != trn.ctr);
    for (int unsigned t = 0; t < TG_N; t++) begin
      wd[t].tag = trn.pc[4+:TG_TW] ^ tg_ftag(t, trn.ghr);
      wd[t].slot = trn.pc[3:1];
      wd[t].ctr  = trn.taken ? ((trn.tc[t] == 3'd7) ? 3'd7 : trn.tc[t] + 3'd1) : ((trn.tc[t] == 3'd0) ? 3'd0 : trn.tc[t] - 3'd1);
      wd[t].u = (p_pred != a_pred) ? (p_pred == trn.taken) : trn.tu[t];
      wv[t]      = trn.valid & p_v & (first == 3'(t) + 3'd1) & ((wd[t].ctr != trn.tc[t]) | (wd[t].u != trn.tu[t]));
    end
    // allocation
    al_try = trn.valid & (p_pred != trn.taken) & (first < 3'(TG_N));
    for (int t = 0; t < TG_N; t++)
    cand[t] = (3'(t) >= first) & ~trn.tu[t] & ~((3'(t) == first) & (skipc == 2'd0) & (t < TG_N-1));
    al_fail = al_try & ~(|cand);
    done = 1'b0;
    for (int t = 0; t < TG_N; t++)
    if (al_try & ~done & (cand[t] | (al_fail & (failc == 2'd3) & (3'(t) == first)))) begin
      done = 1'b1;
      wv[t] = 1'b1;
      wd[t].ctr = trn.taken ? 3'd4 : 3'd3;
      wd[t].u = 1'b0;
    end
    ua_inc = trn.valid & p_v & p_weak & (p_pred != a_pred) & (a_pred == trn.taken);
    ua_dec = trn.valid & p_v & p_weak & (p_pred != a_pred) & (a_pred != trn.taken);
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      skipc <= '0;
      failc <= '0;
      ua <= '0;
    end else begin
      if (al_try) skipc <= skipc + 2'd1;
      if (al_fail) failc <= failc + 2'd1;
      if (ua_inc & (ua != 4'sd7)) ua <= ua + 4'sd1;
      if (ua_dec & (ua != -4'sd8)) ua <= ua - 4'sd1;
    end

  assign tage_req.ren   = f0_fire;
  assign tage_req.raddr = ix;
  lv_f0mux #(
      .N(NT + 1),
      .W(TG_N)
  ) u_wwg (
      .own(1'b0),
      .o  ('0),
      .rdv(rd.valid),
      .ok (f2_ok),
      .go (f1_go),
      .fix(f2_fix),
      .d  (ww_ok),
      .y  (ww_go)
  );
  for (genvar b = 0; b < FSB; b++) begin : g_we
    logic [NT+3:0][TG_N-1:0] c;
    always_comb
      for (int i = 0; i < NT + 4; i++)
        for (int t = 0; t < TG_N; t++) c[i][t] = ww_ok[i][t] & (bk(ww_row[t][0]) == b);
    lv_f0mux #(
        .N(NT + 1),
        .W(TG_N)
    ) u_g (
        .own(1'b0),
        .o  ('0),
        .rdv(rd.valid),
        .ok (f2_ok),
        .go (f1_go),
        .fix(f2_fix),
        .d  (c),
        .y  (tage_req.wen[b])
    );
  end
  for (genvar t = 0; t < TG_N; t++) begin : g_tw
    logic [TXW-1:0] pa;
    if (FSB == 1) begin : g_b1
      assign pa = tg_row(trn.pc, trn.tfx[t]);
    end else begin : g_b2
      assign pa = TXW'({tg_row(trn.pc, trn.tfx[t]), trn.pc[4]});
    end
    assign tage_req.waddr[t] = ww_row[t][FSW+:TG_IW];
    lv_wrbuf #(
        .AW(TXW),
        .DW($bits(tge_t))
    ) u_w (
        .clk,
        .rst_n,
        .push (wv[t]),
        .full (),
        .paddr(pa),
        .pdata(wd[t]),
        .go   (ww_go[t]),
        .v    (ww_v[t]),
        .addr (ww_row[t]),
        .data (tage_req.wdata[t])
    );
  end
endmodule
