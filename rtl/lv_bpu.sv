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
//   * TAGE direction predictor: 8192 bimodal counters and `LV_TG_N tagged tables (4 to 6) with 512
//     entries, each indexed with a longer part of the global history than the one before; the last
//     one uses all `LV_GHR_W bits (tg_len in lv_pkg)
//   * return address stack: a redirect of a branch restores the pointer and the top entry, one of
//     the reorder buffer everything, from the return addresses that have retired (`LV_RAS_COPY)
//   * next-block table: 64 entries in flip-flops with the last prediction for a block
//
// The tables are read with the next fetch address (F0), the SRAMs deliver in F1 into registers, and
// the prediction is made in F2.  By then the block after it is in F1 already.  The next-block table
// has chosen it, so that a taken branch costs nothing when the table is right, and one cycle when
// F2 has to correct it (f2_fix).  The rows of the tagged tables use the history at the entry of the
// block before, so the prediction loop does not have to go through the history hash.  The branch
// just before is not lost: the tags are compared with the full history.
//
// Training of the direction tables (trn): a conditional branch trains them when all older ones are
// resolved, so in program order and not behind a mispredicted one (`LV_TRN_ORD = 0: when it is
// resolved itself).  The entry with the longest history that matched is trained.  Its counter was
// read at the prediction; if one of the last writes (`LV_TRN_LAST) has changed it since, the
// training goes on from there.  If the prediction was wrong, the branch gets one or two entries in
// tables with a longer history, in places that are not marked as useful.  The mark is the number of
// a period, 1 to 3: when these searches have met many more useful entries than free ones, or found
// no room several times, the next period starts, and the marks of the one before count no longer
// (after three periods, one that nobody has replaced counts again).  So most entries that another
// program or an earlier phase has left behind go away without a walk through the tables
// (`LV_TG_AGE = 0: the mark is one bit and stays).
//
// The BTB learns taken branches that were predicted wrong and jumps that it did not know, and
// forgets an entry that points into the middle of an instruction (upd).  After reset it is cleared
// row by row.  A branch that the direction tables know and the BTB does not is followed later, from
// the decode stage on (`LV_BR_LATE, see lv_frontend and lv_core).
//
//   lv_wrbuf  queue for the writes of one table: a table must not read and write the same row in
//             one cycle
//   lv_lastw  the last writes of a table, for records that were read before them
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

// The last N writes of a table.  A record of the training was read long before; if its place has been written since, it gets the
// new value.  It is looked up one cycle before it is worked on, so the write of the record just before it counts, too.
module lv_lastw #(
    parameter int unsigned N  = 2,
    parameter int unsigned KW = 8,
    parameter int unsigned DW = 2
) (
    input  logic          clk,
    rst_n,
    input  logic [KW-1:0] k,    // the next record: its place
    input  logic [DW-1:0] d,    // ... and what it has read there
    output logic [DW-1:0] q,    // the record worked on: present value of its place
    input  logic          wr,   // ... it writes there
    input  logic [DW-1:0] wd
);
  logic [N-1:0] v;
  logic [N-1:0][KW-1:0] lk;
  logic [N-1:0][DW-1:0] ld;
  logic [KW-1:0] kq;
  logic [DW-1:0] dn, dq;
  logic same, wq;  // the place of the record before it; that one has written
  always_comb begin
    dn = d;
    for (int i = N - 1; i >= 0; i--) if (v[i] & (lk[i] == k)) dn = ld[i];
  end
  assign q = (same & wq) ? ld[0] : dq;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      v  <= '0;
      wq <= 1'b0;
    end else begin
      wq <= wr;
      if (wr) for (int i = 0; i < N; i++) v[i] <= (i == 0) | v[(i+N-1)%N];
    end
  always_ff @(posedge clk) begin
    kq   <= k;
    dq   <= dn;
    same <= k == kq;
    if (wr)
      for (int i = 0; i < N; i++) begin
        lk[i] <= (i == 0) ? kq : lk[(i+N-1)%N];
        ld[i] <= (i == 0) ? wd : ld[(i+N-1)%N];
      end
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
    input vpc_t [RAS_N-1:0] cstk,  // return addresses for a redirect of the reorder buffer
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
    output logic un,  // new entries of the tagged tables count (tg_use)
    output logic hold,  // no fetch in this cycle, a write of the BTB has waited for too long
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
  logic cw_v, cw_go, cw_push;
  logic [    1:0] tw_way;
  logic [BXW-1:0] tw_idx;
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
  // In a loop that stays in one row a write could wait as long as the loop runs, and in every round the branch without an entry
  // costs a redirect (`LV_BR_LATE).  After 16 cycles the write gets a cycle without a fetch.
  logic [3:0] tw_age;
  logic tw_gq;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      tw_age <= '0;
      tw_gq  <= 1'b0;
      hold   <= 1'b0;
    end else begin
      tw_gq  <= tw_go;
      tw_age <= (tw_v & ~tw_gq) ? tw_age + 4'(~&tw_age) : '0;
      hold   <= BR_LATE & tw_v & (&tw_age) & ~tw_gq & ~hold;
    end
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
  logic init;  // the BTB is being cleared: the fetch predicts nothing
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
  hback_t f1_hb, f2_hb;  // way back to the history that the rows of this fetch were made of
  logic [RAS_W-1:0] rptr;
  vpc_t ras[0:RAS_N-1];
  vpc_t rtop;  // ras[rptr], in a register: F2 compares it with the block in F1

  // --------------------------------------------------------- bimodal counters
  logic [3:0] cw_mask;
  logic [1:0] cw_ctr, nctr;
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
  logic [NT+3:1][TG_N-1:0][TG_IW-1:0]            fx_c;  // candidates, as in f0_sel
  logic [NT+3:0][ FSB-1:0][ TG_N-1:0][TG_IW-1:0] ix_c;
  logic [FSB-1:0][TG_N-1:0][TG_IW-1:0] ix, f1_tix, f2_tix;
  logic [TG_N-1:0][TXW-1:0] ww_row;  // {row, bank} of the pending writes
  logic [TG_N-1:0] ww_v, ww_go;
  always_comb begin
    f1_fx   = tg_fidxs(f1_ghr);
    fx_c[1] = f1_fx;
    for (int i = 2; i < NT + 3; i++) fx_c[i] = f2_fx;
    fx_c[NT+3] = ~rd.ghr_v ? f1_fx : rd.same ? rd.tfx : rd.fx;  // a redirect brings the hash along
    for (int i = 1; i < NT + 4; i++)
    for (int unsigned b = 0; b < FSB; b++)
    for (int t = 0; t < TG_N; t++) ix_c[i][b][t] = tg_row(bank_pc(f0_cand[i], b), fx_c[i][t]);
    ix_c[0] = f1_tix;
  end
  for (genvar b = 0; b < FSB; b++) begin : g_ix
    for (
        genvar g = 0; g < TG_N; g += 4
    ) begin : g_g  // the first four tables stand together, the others elsewhere
      localparam int unsigned N = (TG_N - g < 4) ? TG_N - g : 4;
      logic [NT+3:0][N-1:0][TG_IW-1:0] c;
      always_comb for (int i = 0; i < NT + 4; i++) c[i] = ix_c[i][b][g+:N];
      lv_f0mux #(
          .N(NT + 1),
          .W(N * TG_IW)
      ) u_a (
          .own(1'b0),
          .o  ('0),
          .rdv(rd.valid),
          .ok (f2_ok),
          .go (f1_go),
          .fix(f2_fix),
          .d  (c),
          .y  (ix[b][g+:N])
      );
    end
  end
`ifndef SYNTHESIS
  // the way back leads to the history that has chosen the rows
  logic [TG_N-1:0][TG_IW-1:0] ck_fx;
  assign ck_fx = tg_fidxs(hist_back(f1_ghr, f1_hb));
  always_ff @(posedge clk)
    if (rst_n)
      for (int unsigned b = 0; b < FSB; b++)
        for (int t = 0; t < TG_N; t++)
          a_rows :
          assert (f1_tix[b][t] == tg_row(bank_pc(f1_pc, b), ck_fx[t]))
          else $error("rows of the tagged tables and history");
`endif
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
  logic [FSB-1:0][TG_N-1:0] tu;  // has been useful
  logic [FSB-1:0][TG_N-1:0] tuse;  // confident enough to be used
  logic signed [3:0] ua;  // >= 0: new entries predict worse than the next shorter history
  // An entry that is useful gets the number of the running period, 1 to 3, and counts as useful until the next one starts.  0: never.
  logic [1:0] ep;
  // both when the block came to F2: the prediction must not change while it waits
  logic f2_un;
  logic [1:0] f2_ep;
  assign un = ua[3];
  always_comb
    for (int b = 0; b < FSB; b++)
      for (int t = 0; t < TG_N; t++) begin
        tm[b][t]   = te[b][t].tag == f2_tf[b][t];
        tu[b][t]   = te[b][t].u == TG_UW'(f2_ep);
        tuse[b][t] = tg_use(tu[b][t], f2_un, te[b][t].ctr);
      end

  logic [FSB-1:0] fst, bv, first1;  // bank with the first 16 bytes; bank with bytes of this fetch
  logic [FSB-1:0][1:0] hit, take;
  logic [NT-1:0] same;
  logic taken, f2_np, eq_ret;
  brty_e          f2_ty;
  vpc_t  [NT-1:0] brpc;
  vpc_t f2_ret, f2_brpc;
  logic [  PSW-1:0]      f2_soff;  // position of the branch that ends the fetch
  logic [     NT:0][5:0] gc;  // new end of the history
  logic [GHR_W-1:0]      f2_nghr;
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
        logic [TG_N-1:0] tv, tc;
        logic dir;
        hit[b][w] = re[b][w].v & (re[b][w].tag == pb[4+BXW+:BTB_TW]) &
            ((bk(f2_pcb[4]) != b) | (re[b][w].off >= f2_pcb[3:1])) & ~f2_np & bv[b];
        for (int t = 0; t < TG_N; t++) begin
          tv[t] = tm[b][t] & tuse[b][t] & (te[b][t].slot == re[b][w].off);
          tc[t] = te[b][t].ctr[2];
        end
        dir = tg_dir(tv, tc, ctr[b][re[b][w].off[2:1]][1]);
        take[b][w] = hit[b][w] & ((re[b][w].ty != BT_COND) | dir);
        f2_tgt[2*b+w] = (re[b][w].ty == BT_RET) ? rtop : {re[b][w].target, 1'b0};
        f2_off[2*b+w] = PSW'({~fst[b], re[b][w].off});
        brpc[2*b+w] = {p[VAW-1:4], re[b][w].off, 1'b0};
        // The block in F1 is the successor of this one.  It is right if the table chose the same branch and target.
        same[2*b+w]    = f2_ntk & (f2_noff == f2_off[2*b+w]) & ((re[b][w].ty == BT_RET) ? eq_ret : (f1_pcb == {re[b][w].target, 1'b0}));
        gc[2*b+w+1] = 6'(hist_tk(f2_ghr, brpc[2*b+w], f2_tgt[2*b+w]));
      end
      first1[b] = re[b][1].off < re[b][0].off;
    end
    gc[0] = f2_ghr[5:0];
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
    f2_meta.hb      = f2_hb;
    f2_meta.ras_ptr = rptr;
    f2_meta.ras_top = rtop;
    for (int k = 0; k < FSB; k++) begin  // in program order
      int unsigned b;
      b               = bk(f2_pc[4] ^ (k == 1));
      f2_meta.s[k].tm = tm[b];
      f2_meta.s[k].tu = tu[b];
      for (int t = 0; t < TG_N; t++) begin
        f2_meta.s[k].slot[t] = te[b][t].slot;
        f2_meta.s[k].tc[t]   = te[b][t].ctr;
      end
      f2_meta.s[k].ctr     = ctr[b];
      f2_meta.s[k].btb_hit = hit[b];
      for (int w = 0; w < 2; w++) f2_meta.s[k].btb_off[w] = re[b][w].off;
    end
  end
  // Every taken branch moves the history by two bits, and its hash only changes the end.  So the choice of the branch,
  // which is late, has few loads although the history is long.
  lv_aomux #(
      .N(NT + 1),
      .W(6)
  ) u_nghr (
      .sel(f2_sel),
      .d  (gc),
      .y  (f2_nghr[5:0])
  );
  assign f2_nghr[GHR_W-1:6] = taken ? f2_ghr[GHR_W-3:4] : f2_ghr[GHR_W-1:6];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f1_ghr <= '0;
      f2_ghr <= '0;
      f2_tf <= '0;
      f2_fx <= '0;
      f1_tix <= '0;
      f2_tix <= '0;
      f1_hb <= '0;
      f2_hb <= '0;
      rptr <= '0;
      rtop <= '0;
      f2_np <= 1'b0;
      f2_ntk <= 1'b0;
      f2_noff <= '0;
      f2_un <= 1'b0;
      f2_ep <= 2'd1;
      for (int i = 0; i < RAS_N; i++) ras[i] <= '0;
    end else begin
      // ---- F1
      f1_tix <= ix;
      if (rd.valid) begin
        if (rd.ghr_v) f1_ghr <= rd.ghr;
        f1_hb <= rd.ghr_v ? rd.hb : hist_mark(f1_ghr, 1'b0);
      end else if (f2_replay) begin
        f1_ghr <= f2_ghr;
        f1_tix <= f2_tix;
        f1_hb  <= f2_hb;
      end else if (|f0_sel[NT+2:2]) begin
        f1_ghr <= f2_nghr;
        f1_hb  <= hist_mark(f2_ghr, ~f0_sel[2]);
      end else if (f1_adv) begin
        f1_ghr <= f1_nghr;
        f1_hb  <= hist_mark(f1_ghr, ne_hit);
      end
      // ---- F2
      if (f1_go) begin
        f2_ghr  <= f1_ghr;
        f2_tix  <= f1_tix;
        f2_hb   <= f1_hb;
        f2_fx   <= f1_fx;
        f2_np   <= f1_nopred | init;
        f2_ntk  <= ne_hit;
        f2_noff <= ne.off;
        f2_un   <= un;
        f2_ep   <= ep;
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
        if (RAS_COPY && rd.ras_v && !rd.ghr_v) begin  // from the reorder buffer
          for (int i = 0; i < RAS_N; i++) ras[i] <= cstk[i];
          rtop <= cstk[rd.ras_ptr];
        end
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
  // The provider (longest matching history) is trained.  If it was wrong, entries of longer histories are allocated.
  // In program order there is one record in a cycle.  Otherwise two branch units can bring two: they wait in a queue, and one
  // is lost if there is no room.
  bptrn_t tin;
  if (NBR == 1 || TRN_ORD) begin : g_t1
    assign tin = trn_i[0];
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
      tin = tq[trp];
      tin.valid = tcn != 0;
    end
  end
  logic [TG_N-1:0] wv;
  tge_t [TG_N-1:0] wd;
  logic [1:0] skipc, failc;  // allocation: vary the table; force after failures
  logic al_try, al_fail, ua_inc, ua_dec;
  logic [TG_N-1:0]
      ph,
      up,
      fs,
      cand;  // provider; tables with a longer history than it; the first of them; those with room
  logic [TG_N-1:0] full;  // from the first one on all entries are in use
  // Present values of the counters that the record trains: the bimodal one, and that of the provider.
  logic [1:0] bctr;
  logic [2:0] pctr, pnew;
  logic pw;  // the counter of the provider changes
  function automatic logic [TG_N-1:0] longest(input logic [TG_N-1:0] h);
    for (int t = 0; t < TG_N; t++) longest[t] = h[t] & ~(|(h >> (t + 1)));
  endfunction
  function automatic logic [2:0] pick(input logic [TG_N-1:0] s, input logic [TG_N-1:0][2:0] c);
    pick = '0;
    for (int t = 0; t < TG_N; t++) pick |= {3{s[t]}} & c[t];
  endfunction
  assign ph = longest(trn.th);
  if (TRN_LAST == 0) begin : g_l0
    assign trn  = tin;
    assign bctr = trn.ctr;
    assign pctr = pick(ph, trn.tc);
  end else begin : g_l1
    logic [ TG_N-1:0] p;
    logic [TG_IW-1:0] fx;
    logic [TG_TW-1:0] ft;
    always_comb begin
      p  = longest(tin.th);
      fx = '0;
      ft = '0;
      for (int t = 0; t < TG_N; t++) begin
        fx |= {TG_IW{p[t]}} & tin.tfx[t];
        ft |= {TG_TW{p[t]}} & tin.tft[t];
      end
    end
    always_ff @(posedge clk) begin
      trn <= tin;
      trn.valid <= rst_n & tin.valid;
    end
    lv_lastw #(
        .N (TRN_LAST),
        .KW(CXW + 2),
        .DW(2)
    ) u_b (
        .clk,
        .rst_n,
        .k (tin.pc[2+:CXW+2]),
        .d (tin.ctr),
        .q (bctr),
        .wr(cw_push),
        .wd(nctr)
    );
    // an entry is known by its table, row, tag and halfword; the row has bit 4 of the address with two banks
    lv_lastw #(
        .N (TRN_LAST),
        .KW(TG_N + TG_IW + TG_TW + 4),
        .DW(3)
    ) u_t (
        .clk,
        .rst_n,
        .k ({p, tg_row(tin.pc, fx), tin.pc[4+:TG_TW] ^ ft, tin.pc[4:1]}),
        .d (pick(p, tin.tc)),
        .q (pctr),
        .wr(pw),
        .wd(pnew)
    );
  end
  always_comb begin
    logic [TG_N-1:0] ah, c2, al;
    logic p_v, p_pred, p_weak, p_use, a_v, a_pred, use_n;
    for (int t = 0; t < TG_N; t++) up[t] = ~(|(trn.th >> t));
    ah = longest(trn.th & ~ph);  // the alternative: the longest one of the others
    p_v = |ph;
    a_v = |ah;
    p_use = |(ph & trn.tu);
    p_pred = p_v ? pctr[2] : bctr[1];
    a_pred = a_v ? (pick(ah, trn.tc) >= 3'd4) : bctr[1];
    p_weak = p_v & ~tg_use(p_use, 1'b0, pctr);
    // counters
    nctr = trn.taken ? ((bctr == 2'd3) ? 2'd3 : bctr + 2'd1) : ((bctr == 2'd0) ? 2'd0 : bctr - 2'd1);
    cw_push = trn.valid & (~p_v | (p_weak & ~a_v)) & (nctr != bctr);
    pnew = trn.taken ? ((pctr == 3'd7) ? 3'd7 : pctr + 3'd1) : ((pctr == 3'd0) ? 3'd0 : pctr - 3'd1);
    pw = trn.valid & p_v & (pnew != pctr);
    use_n = (p_pred != a_pred) ? (p_pred == trn.taken) : p_use;
    // Allocation: the first table with room.  With ageing also a second one, which is not the next table: so a branch that needs a
    // long history gets there soon.
    al_try = trn.valid & (p_pred != trn.taken) & up[TG_N-1];
    for (int t = 0; t < TG_N; t++) begin
      fs[t] = up[t] & ((t == 0) | ~up[(t+TG_N-1)%TG_N]);
      cand[t] = up[t] & ~trn.tu[t] & ~(fs[t] & (skipc[0] == 1'b0) & (TG_AGE | ~skipc[1]) & (t < TG_N-1));
    end
    al_fail = al_try & ~(|cand);
    for (int t = 0; t < TG_N; t++) begin
      c2[t] = TG_AGE & cand[t];
      if (t < 2) c2[t] = 1'b0;
      else c2[t] &= |(cand << (TG_N + 1 - t));  // one of the tables up to t - 2
    end
    for (int t = 0; t < TG_N; t++)
    al[t] = (cand[t] & ~(|(cand << (TG_N - t)))) | (c2[t] & ~(|(c2 << (TG_N - t)))) |
        (~TG_AGE & al_fail & (failc == 2'd3) & fs[t]);
    for (int unsigned t = 0; t < TG_N; t++) begin
      wd[t].tag = trn.pc[4+:TG_TW] ^ trn.tft[t];
      wd[t].slot = trn.pc[3:1];
      wd[t].ctr = ph[t] ? pnew : trn.taken ? 3'd4 : 3'd3;
      wd[t].u = {TG_UW{ph[t] & use_n}} & TG_UW'(ep);
      wv[t] = (ph[t] & (pw | (trn.valid & (use_n != p_use)))) | (al_try & al[t]);
    end
    ua_inc = trn.valid & p_weak & (p_pred != a_pred) & (a_pred == trn.taken);
    ua_dec = trn.valid & p_weak & (p_pred != a_pred) & (a_pred != trn.taken);
    for (int t = 0; t < TG_N; t++) full[t] = up[t] & ~(|((up & ~trn.tu) << (TG_N - 1 - t)));
  end
  // The period changes when the searches for room have met many more useful entries than free ones.  A search that finds no room at
  // all counts more (`LV_TG_AGE): the branch goes on to be predicted wrong until the marks are gone.
  logic al_q, al_room;
  logic [2:0] al_full;
  logic [7:0] tick;
  logic [9:0] tick_n;
  assign tick_n = 10'(tick) + (al_room ? 10'(al_full) - 10'd2 : 10'(al_full) * 10'(TG_WT));
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      skipc <= '0;
      failc <= '0;
      ua <= '0;
      al_q <= 1'b0;
      al_room <= 1'b0;
      al_full <= '0;
      tick <= '0;
      ep <= 2'd1;
    end else begin
      if (al_try) skipc <= skipc + 2'd1;
      if (al_fail) failc <= failc + 2'd1;
      if (ua_inc & (ua != 4'sd7)) ua <= ua + 4'sd1;
      if (ua_dec & (ua != -4'sd8)) ua <= ua - 4'sd1;
      al_q    <= TG_AGE & al_try;
      al_room <= |(up & ~trn.tu);
      al_full <= 3'($countones(full));
      if (al_q) begin
        tick <= (tick_n[9] | tick_n[8]) ? '0 : tick_n[7:0];
        if (tick_n[9:8] == 2'b01) ep <= {^ep, ep[1]};  // 1, 2, 3, 1
      end
    end
`ifndef SYNTHESIS
  // 0 in an entry means that it has never been useful
  always_ff @(posedge clk)
    if (rst_n)
      a_ep :
      assert (ep != 2'd0)
      else $error("number of the period");
`endif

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
