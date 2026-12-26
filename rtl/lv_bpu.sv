// ============================================================================
// Branch prediction unit
//   * 1024-entry (512x2) BTB, two branches per 16-byte block
//   * TAGE direction predictor: 8192 bimodal counters and four tagged tables that
//     are indexed with 8, 18, 36 and 64 bits of global history
//   * return address stack with pointer + top-of-stack repair
//   * next-block table: 64 entries in flip-flops with the last prediction for a block
// The tables are read with the next fetch address (F0), the SRAMs deliver in F1 into registers, and the
// prediction is made in F2.  By then the block after it is in F1 already.  The next-block table has chosen it, so
// that a taken branch costs nothing when the table is right, and one cycle when F2 has to correct it (f2_fix).
// The rows of the tagged tables use the history at the entry of the block before, so
// the prediction loop does not have to go through the history hash.  The branch just
// before is not lost: the tags are compared with the full history.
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
(
    input logic clk,
    input logic rst_n,
    // F0: address of the next fetch, one-hot: redirect, correction of F2 (branch of way 1, of way 0, no
    // branch), block after the one in F1, the one in F1 again
    input logic f0_fire,
    input logic [5:0] f0_sel,
    input vpc_t f0_pc,
    input redirect_t rd,
    // F1
    input vpc_t f1_pc,
    input logic f1_nopred,
    input logic f1_adv,  // block goes to F2
    output vpc_t f1_npc,  // next block according to the next-block table
    // F2
    input vpc_t f2_pc,
    input logic f2_replay,  // the block goes back to F1
    input logic f2_done,  // the block leaves F2: update RAS
    output logic [2:0] f2_sel,  // successor of the block, one-hot: BTB way 1, way 0, next block
    output logic [2:0] f2_fix,  // ... if it is not the one that has been fetched
    output vpc_t [1:0] f2_tgt,
    output vpc_t f2_seq,
    output logic [1:0][2:0] f2_off,  // last halfwords of the two branches
    output bpmeta_t f2_meta,
    // training
    input bpupd_t upd,  // BTB
    input bptrn_t trn,  // direction
    // SRAM macros
    output btb_req_t btb_req,
    input btb_rd_t btb_rd,
    output bht_req_t bht_req,
    input bht_rd_t bht_rd,
    output tage_req_t tage_req,
    input tage_rd_t tage_rd
);
  // ------------------------------------------------------------------- BTB
  logic [BTB_IW-1:0] ridx, widx;
  assign ridx = f0_pc[4+:BTB_IW];
  assign widx = upd.pc[4+:BTB_IW];
  btbe_t [1:0] re;
  logic        rnd;
  logic        wway;
  btbe_t       we;
  assign wway = upd.way_v ? upd.way : rnd;

  // Table writes wait until the block being fetched maps to different rows (three
  // index bits are compared, to keep the F0 address path short).
  // After reset all rows are cleared through the same queue.
  logic tw_v, tw_go, tw_full, tw_q, cl_v;
  // The next address is chosen last: the row is compared with that of every candidate before.
  logic tw_same, cw_same;
  logic [BHT_IW-1:0] cw_row;
  logic [TG_N-1:0] ww_same;
  logic [5:0][2:0] f0_cand;
  assign f0_cand = {
    rd.pc[6:4], f2_tgt[1][6:4], f2_tgt[0][6:4], f2_seq[6:4], f1_npc[6:4], f1_pc[6:4]
  };
  always_comb begin
    tw_same = 1'b0;
    cw_same = 1'b0;
    for (int i = 0; i < 6; i++) begin
      tw_same |= f0_sel[i] & (f0_cand[i] == tw_idx[2:0]);
      cw_same |= f0_sel[i] & (f0_cand[i] == cw_row[2:0]);
    end
  end
  logic [1:0] tw_way;
  logic [BTB_IW-1:0] tw_idx, cl_idx;
  btbe_t tw_e;
  assign tw_go = tw_v & ~(f0_fire & tw_same);
  lv_wrbuf #(
      .AW(BTB_IW),
      .DW(BTB_EW + 2)
  ) u_tw (
      .clk,
      .rst_n,
      .push(upd.valid | cl_v),
      .full(tw_full),
      .paddr(cl_v ? cl_idx : widx),
      .pdata(cl_v ? {2'b11, {BTB_EW{1'b0}}} : {wway, ~wway, we}),
      .go(tw_go),
      .v(tw_v),
      .addr(tw_idx),
      .data({tw_way, tw_e})
  );
  always_comb begin
    we.v      = ~upd.inval;
    we.tag    = upd.pc[4+BTB_IW+:BTB_TW];
    we.off    = upd.pc[3:1];
    we.ty     = upd.ty;
    we.target = upd.target[VAW-1:1];
  end
  assign btb_req.ren   = f0_fire;
  assign btb_req.raddr = ridx;
  assign btb_req.wen   = {2{tw_go}} & tw_way;
  assign btb_req.waddr = tw_idx;
  assign btb_req.wdata = tw_e;
  // outputs of the SRAMs, for the block in F2
  bht_rd_t  ctr;
  tage_rd_t te;
  always_ff @(posedge clk)
    if (f1_adv) begin
      re  <= btb_rd;
      ctr <= bht_rd;
      te  <= tage_rd;
    end
  logic init;  // the BTB is being cleared: no predictions
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rnd <= 1'b0;
      cl_v <= 1'b1;
      cl_idx <= '0;
      init <= 1'b1;
      tw_q <= 1'b0;
    end else begin
      if (upd.valid && !upd.way_v) rnd <= ~rnd;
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
  logic [TG_N-1:0][TG_TW-1:0] f2_tf;  // tags expected for the block
  logic [TG_N-1:0][TG_IW-1:0] f1_fx, f2_fx;  // ... and row hashes
  logic [RAS_W-1:0] rptr;
  vpc_t ras[0:RAS_N-1];
  vpc_t rtop;  // ras[rptr], in a register: F2 compares it with the block in F1

  // --------------------------------------------------------- bimodal counters
  logic [3:0] cw_mask;
  logic [1:0] cw_ctr, nctr;
  logic cw_v, cw_go, cw_push;
  assign cw_go = cw_v & ~(f0_fire & cw_same);
  lv_wrbuf #(
      .AW(BHT_IW),
      .DW(6)
  ) u_cw (
      .clk,
      .rst_n,
      .push(cw_push),
      .full(),
      .paddr(trn.pc[4+:BHT_IW]),
      .pdata({4'b0001 << trn.pc[3:2], nctr}),
      .go(cw_go),
      .v(cw_v),
      .addr(cw_row),
      .data({cw_mask, cw_ctr})
  );
  assign bht_req.ren   = f0_fire;
  assign bht_req.raddr = f0_pc[4+:BHT_IW];
  assign bht_req.wen   = cw_go;
  assign bht_req.wmask = cw_mask;
  assign bht_req.waddr = cw_row;
  assign bht_req.wdata = {4{cw_ctr}};

  // ------------------------------------------------------------ tagged tables
  // Rows of the next block.  A block that is fetched again keeps the rows it was given, so
  // that a branch is always looked up in the same place.
  // The successor is chosen last, after the hash of every candidate.
  logic [TG_N-1:0][TG_IW-1:0] ix_rd, ix_s, ix_t0, ix_t1, ix_nx, ix, f1_tix, f2_tix;
  always_comb
    for (int unsigned t = 0; t < TG_N; t++) begin
      f1_fx[t] = tg_fidx(t, f1_ghr);
      ix_rd[t] = rd.same ? rd.tix[t] : tg_row(rd.pc, tg_fidx(t, rd.ghr_v ? rd.ghr_pre : f1_ghr));
      ix_t1[t] = tg_row(f2_tgt[1], f2_fx[t]);
      ix_t0[t] = tg_row(f2_tgt[0], f2_fx[t]);
      ix_s[t]  = tg_row(f2_seq, f2_fx[t]);
      ix_nx[t] = tg_row(f1_npc, f1_fx[t]);
    end
  logic [5:0][TG_N-1:0][TG_IW-1:0] ix_c;
  assign ix_c = {ix_rd, ix_t1, ix_t0, ix_s, ix_nx, f1_tix};
  lv_aomux #(
      .N(6),
      .W(TG_N * TG_IW)
  ) u_ix (
      .sel(f0_sel),
      .d  (ix_c),
      .y  (ix)
  );
  always_comb
    for (int t = 0; t < TG_N; t++) begin
      ww_same[t] = 1'b0;
      for (int i = 0; i < 6; i++)
      ww_same[t] |= f0_sel[i] & (ix_c[i][t][2:0] == tage_req.waddr[t][2:0]);
    end

  // --------------------------------------------------------- next-block table
  // Written with every prediction of F2.  A block without a taken branch only takes an entry away the second
  // time, so that the end of a loop does not cost the next run of it.
  typedef struct packed {
    logic             twice;   // two blocks without a taken branch in a row take the entry away
    logic [NB_TW-1:0] tag;
    logic [2:0]       off;
    logic             ret;
    logic [NB_LW-1:0] target;  // low part; the rest is that of the block
  } nbe_t;
  logic [NB_N-1:0] nb_v;
  nbe_t            nb   [0:NB_N-1];
  nbe_t ne, nu;
  logic ne_hit, f2_ntk;  // the table predicted a taken branch
  logic [      2:0] f2_noff;
  vpc_t             ne_tgt;
  logic [GHR_W-1:0] f1_nghr;
  assign ne = nb[f1_pc[4+:NB_W]];
  assign ne_hit = nb_v[f1_pc[4 +: NB_W]] & (ne.tag == f1_pc[4+NB_W +: NB_TW]) & (ne.off >= f1_pc[3:1]) & ~f1_nopred & ~init;
  assign ne_tgt = ne.ret ? rtop : {f1_pc[VAW-1:NB_LW+1], ne.target, 1'b0};
  assign f1_npc = ne_hit ? ne_tgt : {f1_pc[VAW-1:4] + 36'd1, 4'b0};
  assign f1_nghr = ne_hit ? hist_tk(f1_ghr, {f1_pc[VAW-1:4], ne.off, 1'b0}, ne_tgt) : f1_ghr;

  // -------------------------------------------------------------------- F2
  logic        [TG_N-1:0] tm;  // tag match
  logic        [TG_N-1:0] tuse;  // ... and confident enough to be used
  logic signed [     3:0] ua;  // >= 0: new entries predict worse than the next shorter history
  always_comb
    for (int t = 0; t < TG_N; t++) begin
      tm[t]   = te[t].tag == f2_tf[t];
      tuse[t] = te[t].u | ua[3] | ((te[t].ctr != 3'd3) & (te[t].ctr != 3'd4));
    end

  logic [1:0] hit, take, dir, same;
  logic taken, first1, f2_np, eq_ret;
  brty_e                        f2_ty;
  vpc_t  [      1:0]            brpc;
  vpc_t                         f2_ret;
  logic  [      2:0][GHR_W-1:0] gc;
  logic  [GHR_W-1:0]            f2_nghr;
  assign f2_seq = {f2_pc[VAW-1:4] + 36'd1, 4'b0};
  assign eq_ret = f1_pc == rtop;
  always_comb begin
    for (int w = 0; w < 2; w++) begin
      logic [TG_N-1:0] tv, td;
      hit[w]  = re[w].v & (re[w].tag == f2_pc[4+BTB_IW +: BTB_TW]) & (re[w].off >= f2_pc[3:1]) & ~f2_np;
      for (int t = 0; t < TG_N; t++) tv[t] = tm[t] & tuse[t] & (te[t].slot == re[w].off);
      for (int t = 0; t < TG_N; t++) begin  // the longest history wins
        td[t] = tv[t] & te[t].ctr[2];
        for (int u = t + 1; u < TG_N; u++) td[t] &= ~tv[u];
      end
      dir[w] = (|td) | (~(|tv) & ctr[re[w].off[2:1]][1]);
      take[w] = hit[w] & ((re[w].ty != BT_COND) | dir[w]);
      f2_tgt[w] = (re[w].ty == BT_RET) ? rtop : {re[w].target, 1'b0};
      f2_off[w] = re[w].off;
      brpc[w] = {f2_pc[VAW-1:4], re[w].off, 1'b0};
      // The block in F1 is the successor of this one.  It is right if the table chose the same branch and target.
      same[w]   = f2_ntk & (f2_noff == re[w].off) & ((re[w].ty == BT_RET) ? eq_ret : (f1_pc == {re[w].target, 1'b0}));
      gc[w+1] = hist_tk(f2_ghr, brpc[w], f2_tgt[w]);
    end
    gc[0]           = f2_ghr;
    first1          = re[1].off < re[0].off;
    f2_sel          = {take[1] & (~take[0] | first1), take[0] & ~(take[1] & first1), ~(|take)};
    f2_fix          = f2_sel & {~same, f2_ntk};
    taken           = |take;
    f2_ty           = re[f2_sel[2]].ty;
    f2_ret          = brpc[f2_sel[2]] + 40'd2;
    f2_meta.taken   = taken;
    f2_meta.target  = f2_tgt[f2_sel[2]];
    f2_meta.ghr     = f2_ghr;
    f2_meta.tix     = f2_tix;
    f2_meta.tm      = tm;
    f2_meta.te      = te;
    f2_meta.ras_ptr = rptr;
    f2_meta.ras_top = rtop;
    f2_meta.ctr     = ctr;
    f2_meta.btb_hit = hit;
    f2_meta.btb_off = f2_off;
  end
  lv_aomux #(
      .N(3),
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
      rptr <= '0;
      rtop <= '0;
      f2_np <= 1'b0;
      f2_ntk <= 1'b0;
      f2_noff <= '0;
      for (int i = 0; i < RAS_N; i++) ras[i] <= '0;
    end else begin
      // ---- F1
      f1_tix <= ix;
      if (rd.valid) begin
        if (rd.ghr_v) f1_ghr <= rd.ghr;
      end else if (f2_replay) begin
        f1_ghr <= f2_ghr;
        f1_tix <= f2_tix;
      end else if (|f0_sel[4:2]) f1_ghr <= f2_nghr;
      else if (f1_adv) f1_ghr <= f1_nghr;
      // ---- F2
      if (f1_adv) begin
        f2_ghr  <= f1_ghr;
        f2_tix  <= f1_tix;
        f2_fx   <= f1_fx;
        f2_np   <= f1_nopred | init;
        f2_ntk  <= ne_hit;
        f2_noff <= ne.off;
        for (int unsigned t = 0; t < TG_N; t++) f2_tf[t] <= f1_pc[4+:TG_TW] ^ tg_ftag(t, f1_ghr);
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
          off: re[f2_sel[2]].off,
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
  for (genvar t = 0; t < TG_N; t++) begin : g_tw
    logic w_v;
    assign tage_req.wen[t] = w_v & ~(f0_fire & ww_same[t]);
    lv_wrbuf #(
        .AW(TG_IW),
        .DW($bits(tge_t))
    ) u_w (
        .clk,
        .rst_n,
        .push(wv[t]),
        .full(),
        .paddr(trn.tix[t]),
        .pdata(wd[t]),
        .go(tage_req.wen[t]),
        .v(w_v),
        .addr(tage_req.waddr[t]),
        .data(tage_req.wdata[t])
    );
  end
endmodule
