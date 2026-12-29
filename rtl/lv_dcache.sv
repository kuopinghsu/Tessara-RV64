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
// lv_dcache : L1 data cache with post-commit write buffer
//
//   * DC_WAYS ways of 4 KiB, one page each, with 64-byte lines: more ways and not more sets make it larger, so that a line has
//     one place, whatever its virtual address is; VIPT, write-back, write-allocate, tree PLRU
//   * non-blocking: NMSHR outstanding line fills, critical beat first; loads can take their data
//     straight from a filling MSHR
//   * WB_N x 16-byte coalescing write buffer; loads see it as an overlay; can be reduced to one
//     register (SB_ON); beside a port for store addresses, a store can join an entry even while it
//     is being written (WJOIN)
//   * a line that a store has waited for stays until this store is written (wown): lines that have
//     to share a way, see below, would otherwise replace each other for ever before any store gets
//     through
//   * NEV evict buffers, used in turn
//   * stream prefetcher: PS_N ascending streams, up to PS_DEG lines ahead
//   * NLP load ports, each with its own copy of the tag and data arrays; every write goes to all
//     copies
//   * operations on one line: write back, invalidate (Zicbom), fill with zeros (Zicboz); write back
//     all dirty lines (for FENCE.I)
//
// The array pipeline never stalls.  Array accesses are scheduled at the issue stage: every slot in
// which no port loads can carry one fill/evict beat, or one write-buffer or prefetch probe (tags)
// together with one write-buffer write (data).  Evictions and probes read copy 0 and use the lookup
// of port 0.
//   IS grant -> i0 (RR) -> i1 (M1: arrays addressed) -> i2 (M2: SRAM access) -> i3 (M3)
//
// The SRAM outputs go straight into registers, so tags and data can be used in M3.  To have the
// data of the right way at once, the lowest PTG_W bits of all tags are kept in flip-flops and
// compared in M2: at most one way of a set matches, because a line replaces the one with the same
// bits.  M3 compares the rest.
//
// With more ways every choice among them has more inputs.  So they are made one-hot, with AND-OR, and
// the fill engine reads what it has to know about a set into registers before it chooses a victim.
// ============================================================================
module lv_dcache
  import lv_pkg::*;
(
    input  logic                             clk,
    input  logic                             rst_n,
    // array slot scheduling
    input  logic                             arr_gnt,
    output logic                             arr_urgent,  // blocks loads in this cycle
    output logic                             arr_urg_n,   // ... in the next cycle
    // load pipes
    input  logic        [  NLP-1:0]          m1_rd,
    input  logic        [  NLP-1:0][   11:3] m1_idx,
    input  logic        [  NLP-1:0]          m3_v,
    input  logic        [  NLP-1:0][PAW-1:3] m2_pa,       // address of the next M3
    input  logic        [  NLP-1:0][PAW-1:3] m3_pa,
    output logic        [  NLP-1:0]          m3_hit,
    output logic        [  NLP-1:0]          m3_err,
    output logic        [  NLP-1:0][   63:0] m3_data,
    // miss allocation (one cycle after M3)
    input  logic                             mq_v,
    input  logic        [  PAW-1:4]          mq_pa,
    output logic                             mq_full,
    output logic        [  MSW-1:0]          mq_id,
    output logic        [NMSHR-1:0]          ms_v,
    output logic        [NMSHR-1:0][    3:0] ms_beat,
    // committed stores
    input  logic                             enq_v,
    input  logic        [  PAW-1:3]          enq_pa,
    input  logic        [      7:0]          enq_mask,
    input  logic        [     63:0]          enq_data,
    output logic                             enq_rdy,
    output logic                             wb_empty,
    input  logic                             wb_drain,
    // write back all dirty lines
    input  logic                             clean_req,
    output logic                             clean_done,
    // one line: write it back if it is dirty (cb_wr), invalidate it (cb_inv), fill it with zeros (cb_zero, with cb_inv)
    input  logic                             cb_req,
    input  logic        [  PAW-1:6]          cb_line,
    input  logic                             cb_wr,
    input  logic                             cb_inv,
    input  logic                             cb_zero,
    output logic                             cb_done,
    output logic                             cb_busy,     // such a line is on its way to memory
    input  logic        [  PAW-1:6]          rsv_line,    // line of a reservation (lr)
    output logic                             rsv_out,     // another line takes its place
    // AXI
    output logic                             ar_valid,
    input  logic                             ar_ready,
    output logic        [  PAW-1:0]          ar_addr,
    output logic        [  MSW-1:0]          ar_id,
    input  logic                             r_valid,
    input  logic        [  MSW-1:0]          r_id,
    input  logic        [    127:0]          r_data,
    input  logic                             r_err,
    input  logic                             r_last,
    output logic                             aw_valid,
    input  logic                             aw_ready,
    output logic        [  PAW-1:0]          aw_addr,
    output logic        [  EVW-1:0]          aw_id,
    output logic                             w_valid,
    input  logic                             w_ready,
    output logic        [    127:0]          w_data,
    output logic                             w_last,
    input  logic                             b_valid,
    input  logic        [  EVW-1:0]          b_id,
    output logic                             ev_miss,
    output ev_dc_t                           ev_dc,
    // SRAM macros
    output dc_tag_req_t [  NLP-1:0]          tag_req,     // [copy]
    input  dc_tag_rd_t  [  NLP-1:0]          tag_rd,
    output dc_dat_req_t [  NLP-1:0]          dat_req,
    input  dc_dat_rd_t  [  NLP-1:0]          dat_rd
);
  localparam int unsigned W = DC_WAYS;
  localparam int unsigned WW = $clog2(W);
  localparam int unsigned UTG_W = TAG_W - PTG_W;  // tag without its low bits

  // way, binary and one-hot
  function automatic logic [W-1:0] oh(input logic [WW-1:0] x);
    oh = W'(1) << x;
  endfunction
  function automatic logic [WW-1:0] enc(input logic [W-1:0] x);
    enc = '0;
    for (int w = 0; w < W; w++) enc |= {WW{x[w]}} & WW'(w);
  endfunction
  // A set that is known one cycle before its row is read: two one-hot halves in registers, one AND for each set behind them.
  function automatic logic [15:0] pre(input logic [SET_W-1:0] s);
    pre = {8'd1 << s[5:3], 8'd1 << s[2:0]};
  endfunction
  function automatic logic [SETS-1:0] row(input logic [15:0] p);
    for (int s = 0; s < SETS; s++) row[s] = p[8+s/8] & p[s%8];
  endfunction

  // ==================================================================== state
  // A line that leaves disappears from val and dirty one cycle after the decision: see M2.
  logic [W-1:0][SETS-1:0] val, dirty;
  logic [   W-1:0][SETS-1:0][PTG_W-1:0] ptg;  // lowest tag bits
  // tree PLRU in heap order: node 1 is the root, a set bit points to the upper half; bit 0 is not used
  logic [SETS-1:0][W-1:0] plru;

  // MSHRs.  mz: a line of zeros from cbo.zero, newer than the memory
  typedef enum logic [2:0] {
    MS_FREE,
    MS_REQ,
    MS_WAIT,
    MS_FULL,
    MS_INST,
    MS_ERR
  } ms_e;
  ms_e                       mst   [0:NMSHR-1];
  // Never write mline[i][a:b]: Yosys takes the wrong bits when the elements of an array do not start at bit 0.
  // Read the whole element into a wire first (fa_*, wa_*, wset).
  logic [  PAW-1:6]          mline [0:NMSHR-1];
  logic [NMSHR-1:0][    3:0] mbeat;
  logic [NMSHR-1:0][    1:0] mptr;
  logic [NMSHR-1:0]          merr;
  logic [NMSHR-1:0]          mz;
  logic [      3:0]          mtmr  [0:NMSHR-1];
  logic [      3:0][  127:0] mdat  [0:NMSHR-1];
  // The request must not overtake the write of the same line, which this evict buffer holds.  The low tag bits decide:
  // another line with the same ones waits as well.  Known when the miss register is taken, because the line has left the
  // cache before.  The answer of the bus clears the bit.
  logic [NMSHR-1:0][NEV-1:0] mdep;

  // write buffer
  typedef enum logic [2:0] {
    W_IDLE,
    W_VALID,
    W_PROBE,
    W_HIT,
    W_WRITE,
    W_WAITM,
    W_FULL
  } wb_e;
  wb_e wst[0:WB_N-1];
  logic [PAW-1:4] wadr[0:WB_N-1];  // see mline
  logic [15:0] wmsk[0:WB_N-1];
  logic [127:0] wdat[0:WB_N-1];
  logic [WW-1:0] wway[0:WB_N-1];
  logic [MSW-1:0] wmid[0:WB_N-1];
  logic [WB_N-1:0] wown;  // the line has come for this store, into wway, and must not leave before the store is written
  logic wkeep;  // the fill engine has met such a line and waits
  // A store for an entry that is just being written: the array takes mask and data in i1, so its bytes come too late.
  // Without a port for store addresses the store waits until the entry is free.  With the port loads start earlier, the
  // arrays are free more often, entries are written sooner, and that would happen too often.  There the store joins the
  // entry: the entry keeps these bytes alone and is written once more.
  localparam bit WJOIN = SB_ON && NSP != 0;
  logic wjv, wjb;  // a store has joined the entry in i2: before this cycle, up to now
  logic [15:0] wjm;  // its bytes, if it came before this cycle
  logic wjl;  // the line of the entry in i2 has been chosen to leave the cache
  wire [WB_N-1:0] wurg = wown & {WB_N{wkeep}};  // it waits for one of these stores

  // Evict buffers, used in turn: the lines go to the bus in the order in which they were chosen, the answers come in any order.
  // Two writes of the same line are never open together, because the bus does not keep the order of different IDs: see pev.
  localparam int unsigned KEY_W = SET_W + PTG_W;  // set and low tag bits
  logic [NEV-1:0] ev_v, ev_aw, ev_cb;
  logic [NEV-1:0][3:0] ev_got;
  logic [NEV-1:0][KEY_W-1:0] ev_key;  // known at once, the rest of the address only with the first beat
  logic [NEV-1:0][UTG_W-1:0] ev_tag;
  logic [NEV-1:0] ev_st;  // cbo.clean: the line stays in the cache, in this way
  logic [NEV-1:0][WW-1:0] ev_wy;
  logic [3:0][127:0] ev_dat[0:NEV-1];
  logic [EVW-1:0] evh, eva;  // the next one to be filled, the next one to be sent

  // =========================================================== internal ops
  typedef struct packed {
    logic             ev,    fill;  // evict read / fill write
    logic             first, last;
    logic [SET_W-1:0] set;
    logic [WW-1:0]    way;
    logic [1:0]       beat;
    logic [MSW-1:0]   m;
    logic [EVW-1:0]   eb;
    logic             p_v,   w_v;   // write buffer probe / write
    logic             f_v;          // prefetch probe
    logic [WB_W-1:0]  p_e,   w_e;
  } iop_t;
  iop_t is_op, i0, i1, i2, i3;

  typedef enum logic [2:0] {
    FE_IDLE,
    FE_TAG,
    FE_PICK,
    FE_EV,
    FE_FILL,
    FE_CSCAN,
    FE_CEV,
    FE_CWAIT
  } fe_e;
  fe_e              fst;
  logic [  MSW-1:0] fm;
  logic [SET_W-1:0] fset;
  logic [   WW-1:0] fway;
  logic [      1:0] fcnt;
  logic [  EVW-1:0] feb;
  logic             fe_op;
  assign fe_op = (fst == FE_EV) | (fst == FE_FILL) | (fst == FE_CEV);

  // Operation on one line (Zicbom).  It has the fill engine for itself, which stays in FE_IDLE, and probes the tags in
  // the way of the prefetcher, with the line in pf_line.
  // A line of zeros (Zicboz) begins like an invalidation.  In the cycle in which the old line disappears from the arrays the new
  // one appears in a miss register, as if the memory had just answered, and the fill engine installs it later.  So a page walk
  // that looks in between never gets old data from the memory.  The fill engine has no part in it: it may still be busy with a
  // line of another set, usually the zeros before, and lets the probe pass between two beats.
  typedef enum logic [2:0] {
    CB_IDLE,
    CB_PRB,
    CB_RES,
    CB_ACT,
    CB_EV
  } cb_e;
  cb_e cst;
  logic cb_ok, cb_hit, cb_ev, cb_end, cbz_go, cbz_again, cbz_par;
  logic [WW-1:0] cb_way;

  // prefetcher
  logic pf_want, pf_room, pf_alloc;
  logic [PAW-1:6] pf_line;

  // write buffer scheduling
  logic [WB_N-1:0] wv, wcanw, wcanp, wcw, wcp;
  logic [WB_W-1:0] wsel_w, wsel_p, wlast;
  localparam int unsigned WC_W = (WB_N > 15) ? WB_W + 1 : 4;
  logic [WC_W-1:0] wcnt;
  logic [     3:0] widle;
  logic whold, ms_full;
  logic pick_now;  // a victim is being chosen in this cycle
  logic pick_w;  // it only waits for a free evict buffer
  assign pick_now = (fst == FE_PICK) | (fst == FE_CSCAN);
  // the fill level is a scheduling hint: one cycle old is good enough
  logic wlow, whigh;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wlow  <= 1'b1;
      whigh <= 1'b0;
    end else begin
      wlow  <= (wcnt < WC_W'(4));
      whigh <= (wcnt >= WC_W'(6));
    end
  assign whold = SB_ON & ~wb_drain & (widle != 4'd15) & wlow;
  always_comb begin
    wcnt   = '0;
    wsel_w = '0;
    wsel_p = '0;
    for (int e = 0; e < WB_N; e++) begin
      wv[e]    = wst[e] != W_IDLE;
      wcnt     = wcnt + WC_W'(wv[e]);
      wcanw[e] = (wst[e] == W_HIT) & ~pick_now & ~(whold && wlast == WB_W'(e) && !wurg[e]);
      wcanp[e] = (wst[e] == W_VALID) & ~(whold && wlast == WB_W'(e) && !wurg[e]);
    end
    // without waiting for more bytes, and first
    wcw = (|(wcanw & wurg)) ? wcanw & wurg : wcanw;
    wcp = (|(wcanp & wurg)) ? wcanp & wurg : wcanp;
    for (int e = WB_N - 1; e >= 0; e--) begin
      if (wcw[e]) wsel_w = WB_W'(e);
      if (wcp[e]) wsel_p = WB_W'(e);
    end
  end
  assign wb_empty = ~(|wv);
  // Work left after the operations of this cycle.  A probe that waits for a prefetch counts one cycle later.
  logic wmore;
  assign wmore = (|(wcanw & (wcanw - 1'b1))) | (|(wcanp & (wcanp - 1'b1)));
  // Decided one cycle ahead.  While it is set nobody else uses the arrays, so a
  // fill or an eviction moves in every cycle and its last beat is known.  Loads go on while the memory is slow to take the lines
  // that are written back and all evict buffers are in use.
  assign arr_urg_n = (pick_now & ~pick_w) | (cst == CB_PRB) | (fe_op & ~(arr_urgent & (fcnt == 2'd3) & (fst != FE_EV)))
                   | ((whigh | wb_drain) & (arr_urgent & ~fe_op ? wmore : ((|wcanw) | (|wcanp))));
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) arr_urgent <= 1'b0;
    else arr_urgent <= arr_urg_n;

  always_comb begin
    is_op = '0;
    if (arr_gnt) begin
      if (fe_op && cst != CB_PRB) begin
        is_op.ev    = (fst == FE_EV) | (fst == FE_CEV);
        is_op.fill  = (fst == FE_FILL);
        is_op.first = (fcnt == 2'd0);
        is_op.last  = (fcnt == 2'd3);
        is_op.set   = fset;
        is_op.way = fway;
        is_op.beat = fcnt;
        is_op.m = fm;
        is_op.eb = feb;
      end else begin
        is_op.w_v = |wcanw;
        is_op.w_e = wsel_w;
        // A prefetch goes first, there is at most one in six cycles.  A row of stores would keep it away from the lines that they
        // need next.
        is_op.p_v = (|wcanp) & ~pf_want;
        is_op.p_e = wsel_p;
        is_op.f_v = pf_want | (cst == CB_PRB);
      end
    end
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      i0 <= '0;
      i1 <= '0;
      i2 <= '0;
      i3 <= '0;
    end else begin
      i0 <= is_op;
      i1 <= i0;
      i2 <= i1;
      i3 <= i2;
    end

  // =================================================================== arrays
  logic                              t_we;
  logic       [SET_W-1:0]            t_iset;  // set of the internal operation
  logic       [  NLP-1:0][SET_W-1:0] t_set;
  dc_tag_rd_t [  NLP-1:0]            tq;
  assign t_we = i1.fill & i1.last;
  logic [PAW-1:4]
      wa_p, wa_w, wa_0;  // write-buffer addresses of the operations in the array pipeline
  // The data that are written go to every way of every copy.  All selects of i1 are decoded one cycle before, so that only the
  // AND-OR is left in front of so many memories.  What they select does not change in i0 and i1: only a store can still join
  // its entry.
  logic [W-1:0] i0_wo, i1_wo;  // way
  logic [NMSHR-1:0][3:0] i1_fs;  // beat of a miss register that is written
  logic [WB_N-1:0] i1_ws;  // entry of the write buffer that is written
  logic [PAW-1:6] fa_0;
  logic [PAW-1:12] fa_1;  // address of the line that is filled
  logic [WB_N-1:0][SET_W-1:0] wset;
  assign wa_p  = wadr[i1.p_e];
  assign wa_w  = wadr[i1.w_e];
  assign wa_0  = wadr[i0.w_e];
  assign fa_0  = mline[i0.m];
  assign i0_wo = oh(i0.w_v ? wway[i0.w_e] : i0.way);
  always_ff @(posedge clk) begin
    i1_wo <= i0_wo;
    fa_1  <= fa_0[PAW-1:12];
    for (int k = 0; k < NMSHR; k++)
    for (int b = 0; b < 4; b++) i1_fs[k][b] <= i0.fill & (i0.m == MSW'(k)) & (i0.beat == 2'(b));
    for (int e = 0; e < WB_N; e++) i1_ws[e] <= i0.w_v & (i0.w_e == WB_W'(e));
  end
  always_comb
    for (int e = 0; e < WB_N; e++) begin
      logic [PAW-1:4] t;
      t = wadr[e];
      wset[e] = t[11:6];
    end
  assign t_iset = i1.p_v ? wa_p[11:6] : i1.f_v ? pf_line[11:6] : i1.set;
  always_comb
    for (int c = 0; c < NLP; c++) begin
      t_set[c]         = m1_rd[c] ? m1_idx[c][11:6] : t_iset;
      tag_req[c].en    = m1_rd[c] | t_we | ((c == 0) & (i1.p_v | i1.f_v | (i1.ev & i1.first)));
      tag_req[c].we    = t_we;
      tag_req[c].wmask = i1_wo;
      tag_req[c].addr  = t_set[c];
      tag_req[c].wdata = {W{fa_1[PAW-1-:DTG_W]}};
    end

  logic       [  W-1:0] d_we;
  logic       [   15:0] d_ms;
  logic       [  127:0] d_wd;
  dc_dat_rd_t [NLP-1:0] dq;
  always_comb begin
    d_we = {W{i1.fill | i1.w_v}} & i1_wo;
    d_ms = {16{i1.fill}};
    d_wd = '0;
    for (int k = 0; k < NMSHR; k++)
    for (int b = 0; b < 4; b++) d_wd |= {128{i1_fs[k][b]}} & mdat[k][b];
    for (int e = 0; e < WB_N; e++) begin
      d_ms |= {16{i1_ws[e]}} & wmsk[e];
      d_wd |= {128{i1_ws[e]}} & wdat[e];
    end
    for (int c = 0; c < NLP; c++) begin
      dat_req[c].we    = d_we;
      dat_req[c].addr  = m1_rd[c] ? m1_idx[c][11:4] : i1.w_v ? wa_w[11:4] : {i1.set, i1.beat};
      dat_req[c].wmask = d_ms;
      dat_req[c].wdata = d_wd;
      dat_req[c].en    = {W{m1_rd[c]}} | d_we | ({W{(c == 0) & i1.ev}} & i1_wo);
    end
  end

  // outputs of the SRAMs, for the operations in M3
  always_ff @(posedge clk) begin
    tq <= tag_rd;
    dq <= dat_rd;
  end

  // Valid and low tag bits are read in M2, behind a register: in M1 the address comes late.  The arrays give the line that was
  // there in M1, and M2 has to agree with them, so val changes one cycle late when a line leaves.  A line that comes is written
  // in a slot without a load.
  logic [NLP-1:0]       m2_hi;
  logic [NLP-1:0][15:0] m2_set;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      m2_hi  <= '0;
      m2_set <= '0;
    end else
      for (int c = 0; c < NLP; c++) begin
        m2_hi[c]  <= m1_idx[c][3];
        m2_set[c] <= pre(t_set[c]);
      end

  // ================================================================ M3 lookup
  logic [NLP-1:0][PAW-1:4]      cpa;
  logic [NLP-1:0][  W-1:0]      hw;  // the only way that can have the line
  logic [NLP-1:0][  W-1:0]      ht;  // ... and it has it
  logic [NLP-1:0][  W-1:0][1:0] hwh;  // hw for each half of the 16 bytes
  // address to compare: of the load, or (port 0) of an internal probe, never both
  logic [NLP-1:0][PAW-1:4]      cpa_n;
  always_comb begin
    for (int c = 0; c < NLP; c++) cpa_n[c] = m2_pa[c][PAW-1:4];
    if (i2.f_v) cpa_n[0] = {pf_line, 2'b00};
    else if (i2.p_v) cpa_n[0] = wadr[i2.p_e];
  end
  // The addresses are compared at the end of M2, so that M3 starts with the way select.  A miss
  // register or write buffer entry that is allocated in the same cycle is compared with its new address.
  // The entry has to be in use as well, so M3 starts with registers that select data.
  logic [  NLP-1:0][NMSHR-1:0] msel;  // the data come from this miss register
  // The offset in the line is not translated: every miss register is read in M2 already, with
  // the beat that arrives in this cycle.
  logic [  NLP-1:0][NMSHR-1:0] mbq_n;  // the beat is there
  logic [NMSHR-1:0]            msv_n;  // state in the next cycle
  logic [WB_N-1:0] wal, wv_n;
  logic emany;
  logic [WB_W-1:0] efi;
  logic [MSW-1:0] q_fid;
  logic [NLP-1:0][NMSHR-1:0][63:0] mdq;
  logic [NLP-1:0][WB_N-1:0][1:0] wmh;  // address match and half of the 16 bytes
  always_comb begin
    for (int k = 0; k < NMSHR; k++) msv_n[k] = ms_v[k] & ~(i2.fill & i2.last & (i2.m == MSW'(k)));
    for (int e = 0; e < WB_N; e++) begin
      wal[e]  = enq_v & enq_rdy & ~emany & (efi == WB_W'(e));
      wv_n[e] = wal[e] | (wv[e] & ~(i2.w_v & (i2.w_e == WB_W'(e)) & ~wjb));
    end
    for (int c = 0; c < NLP; c++)
    for (int k = 0; k < NMSHR; k++)
    mbq_n[c][k] = ~((ev_miss | pf_alloc) && q_fid == MSW'(k)) & (mbeat[k][m2_pa[c][5:4]] | (r_valid && r_id == MSW'(k) && mptr[k] == m2_pa[c][5:4]));
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      msel <= '0;
      wmh  <= '0;
    end else
      for (int c = 0; c < NLP; c++) begin
        for (int k = 0; k < NMSHR; k++)
        msel[c][k] <= msv_n[k] & mbq_n[c][k] & (mline[k] == cpa_n[c][PAW-1:6]);
        for (int e = 0; e < WB_N; e++)
        for (int h = 0; h < 2; h++)
        wmh[c][e][h] <= wv_n[e] & ((wal[e] ? enq_pa[PAW-1:4] : wadr[e]) == m2_pa[c][PAW-1:4]) & (m2_pa[c][3] == 1'(h));
      end
  always_ff @(posedge clk)
    for (int c = 0; c < NLP; c++)
      for (int k = 0; k < NMSHR; k++) begin
        logic [127:0] q;
        q = (r_valid && r_id == MSW'(k) && mptr[k] == m2_pa[c][5:4]) ? r_data : mdat[k][m2_pa[c][5:4]];
        mdq[c][k] <= m2_pa[c][3] ? q[127:64] : q[63:0];
      end
  always_ff @(posedge clk) begin
    cpa <= cpa_n;
  end
  logic [NLP-1:0][W-1:0] hw_n;
  always_comb
    for (int c = 0; c < NLP; c++) begin
      logic [SETS-1:0] r;
      r = row(m2_set[c]);
      for (int w = 0; w < W; w++) begin
        logic [PTG_W:0] q;
        q = '0;
        for (int s = 0; s < SETS; s++) q |= {(PTG_W + 1) {r[s]}} & {val[w][s], ptg[w][s]};
        hw_n[c][w] = q[PTG_W] & (q[PTG_W-1:0] == cpa_n[c][12+:PTG_W]);
      end
    end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      hw  <= '0;
      hwh <= '0;
    end else begin
      hw <= hw_n;
      for (int c = 0; c < NLP; c++)
      for (int w = 0; w < W; w++) hwh[c][w] <= {hw_n[c][w] & m2_hi[c], hw_n[c][w] & ~m2_hi[c]};
    end
  always_comb
    for (int c = 0; c < NLP; c++)
      for (int w = 0; w < W; w++)
        ht[c][w] = hw[c][w] & (tq[c][w][DTG_W-1-:UTG_W] == cpa[c][PAW-1-:UTG_W]);
`ifndef SYNTHESIS
  logic [1:0] cbz_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) cbz_q <= '0;
    else cbz_q <= {cbz_q[0], cbz_go};
  always_ff @(posedge clk or negedge rst_n)
    if (rst_n)
      for (int c = 0; c < NLP; c++) begin
        for (int k = 0; k < NMSHR; k++)
        if (m3_v[c] && !cbz_q[0])  // a lookup that was in M2 when a line of zeros appeared: before it
          a_ms :
          assert ((msel[c][k] == (ms_v[k] && mline[k] == cpa[c][PAW-1:6] && mbeat[k][cpa[c][5:4]]) || merr[k]) &&
          (!msel[c][k] || mdq[c][k] == mdat[k][cpa[c][5:4]][{m3_pa[c][3], 6'd0} +: 64]))
          else $error("early look at a miss register");
        a_one :  // the data of several ways would be mixed
        assert ($onehot0(hw[c]))
        else $error("two lines of a set have the same low tag bits");
        if (m3_v[c] && !cbz_q[1])  // it was in M1: finds both, and takes the zeros
          a_mw :
          assert (!((|msel[c]) && (|ht[c])))
          else $error("line in the cache and in a miss register");
        for (int e = 0; e < WB_N; e++)
        if (m3_v[c])
          a_wm :  // an entry that a bus error has just emptied may match: it has no bytes
          assert (wmh[c][e] == ({2{wv[e] && wadr[e] == m3_pa[c][PAW-1:4]}} & {m3_pa[c][3], ~m3_pa[c][3]}) || wmsk[e] == '0)
          else $error("early look at the write buffer");
      end
`endif
  always_comb
    for (int c = 0; c < NLP; c++) begin
      logic [63:0] dc, dw, dwm;
      // A line in a miss register is not in the array, but another one with the same low tag bits can be.
      for (int b = 0; b < 64; b++) begin
        logic [  2*W-1:0] t;
        logic [NMSHR-1:0] u;
        for (int w = 0; w < W; w++)
        for (int h = 0; h < 2; h++) t[2*w+h] = hwh[c][w][h] & dq[c][w][64*h+b];
        for (int k = 0; k < NMSHR; k++) u[k] = msel[c][k] & mdq[c][k][b];
        dc[b] = ((|t) & ~(|msel[c])) | (|u);
      end
      m3_err[c] = |(msel[c] & merr);
      // write buffer overlay
      for (int b = 0; b < 8; b++) begin
        logic [2*WB_N-1:0]             h;
        logic [       7:0][2*WB_N-1:0] t;
        for (int e = 0; e < WB_N; e++)
        for (int u = 0; u < 2; u++) begin
          h[2*e+u] = wmh[c][e][u] & wmsk[e][{1'(u), 3'(b)}];
          for (int i = 0; i < 8; i++) t[i][2*e+u] = h[2*e+u] & wdat[e][{1'(u), 3'(b), 3'(i)}];
        end
        dwm[b*8+:8] = {8{|h}};
        for (int i = 0; i < 8; i++) dw[b*8+i] = |t[i];
      end
      m3_hit[c]  = (|ht[c]) | (|msel[c]);
      m3_data[c] = (dc & ~dwm) | dw;
    end

  // write buffer probe result
  logic p_hit;
  logic evict_now, evict_go;
  logic evict_q;  // one cycle later: fset and fway have the line, val has it for the last time
  logic [SET_W-1:0] pset;  // set of the line in MSHR fm
  logic [W-1:0] vic;  // the way that this line takes, one-hot
  always_comb begin
    logic [W-1:0] v;
    for (int w = 0; w < W; w++) v[w] = val[w][cpa[0][11:6]];
    if (evict_q && fset == cpa[0][11:6]) v &= ~oh(fway);
    // the late decision of this cycle comes last
    p_hit = (|(ht[0] & v)) & ~(evict_now & (pset == cpa[0][11:6]) & (|(ht[0] & vic)));
  end

  // ========================================================= miss allocation
  logic q_v, q_wb;
  logic [ PAW-1:4] q_pa;
  logic [WB_W-1:0] wq_e;
  logic wq_v, pq_v;
  logic [PAW-1:4] wq_pa;
  logic q_match, q_free;
  logic [MSW-1:0] q_mid;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wq_v  <= 1'b0;
      pq_v  <= 1'b0;
      wq_e  <= '0;
      wq_pa <= '0;
    end else begin
      wq_v  <= i3.p_v & ~(|ht[0]);
      pq_v  <= i3.f_v & ~(|ht[0]) & (cst != CB_RES);
      wq_e  <= i3.p_e;
      wq_pa <= cpa[0];
    end
  assign q_wb = wq_v;
  assign q_v  = mq_v | wq_v;
  assign q_pa = (wq_v | pq_v) ? wq_pa : mq_pa;
  always_comb begin
    q_match = 1'b0;
    q_mid   = '0;
    q_free  = 1'b0;
    q_fid   = '0;
    for (int k = NMSHR - 1; k >= 0; k--) begin
      if (ms_v[k] && mline[k] == q_pa[PAW-1:6]) begin
        q_match = 1'b1;
        q_mid   = MSW'(k);
      end
      if (!ms_v[k]) begin
        q_free = 1'b1;
        q_fid  = MSW'(k);
      end
    end
  end
  assign mq_full = ~q_match & ~q_free;
  assign mq_id = q_match ? q_mid : q_fid;
  assign ev_miss = q_v & ~q_match & q_free;
  assign ms_full = &ms_v;
  assign pf_alloc = pq_v & ~q_match & pf_room;
  assign ms_beat = mbeat;
  always_comb for (int k = 0; k < NMSHR; k++) ms_v[k] = mst[k] != MS_FREE;

  // ======================================================== stream prefetcher
  // A demand miss opens a stream; the stream starts fetching ahead when the
  // next line is touched as well.  Streams end at the page boundary, so every
  // prefetched line lies in a page the program has accessed.  A prefetch takes
  // the path of a write-buffer probe and leaves some MSHRs to loads and stores.
  localparam int unsigned PS_W = $clog2(PS_N);
  logic [PS_N-1:0] ps_v, ps_c;
  logic [PAW-1:12] ps_pg[0:PS_N-1];
  logic [PS_N-1:0][6:0] ps_exp, ps_nxt;  // next line expected / to prefetch
  logic [PS_W-1:0] ps_rr, pf_s, pf_sq;
  logic pf_busy, pf_f4, ps_any;
  logic [NLP-1:0]          tch_v;  // lines touched
  logic [NLP-1:0][PAW-1:6] tch_l;
  logic [PS_N-1:0] ps_hit, ps_w;
  always_comb begin
    logic [MSW:0] fr;
    fr = '0;
    for (int k = 0; k < NMSHR; k++) fr = fr + {{MSW{1'b0}}, ~ms_v[k]};
    pf_room = fr >= (MSW + 1)'(PS_FREE);
    ps_any = 1'b0;
    pf_s = '0;
    for (int k = PS_N - 1; k >= 0; k--) begin
      ps_hit[k] = 1'b0;
      for (int c = 0; c < NLP; c++)
      ps_hit[k] |= ps_v[k] & tch_v[c] & (tch_l[c] == {ps_pg[k], ps_exp[k][5:0]}) & ~ps_exp[k][6];
      ps_w[k] = ps_v[k] & ps_c[k] & ~ps_nxt[k][6] & (7'(ps_nxt[k] - ps_exp[k]) < 7'(PS_DEG));
      if (ps_w[k]) begin
        ps_any = 1'b1;
        pf_s   = PS_W'(k);
      end
    end
  end
  assign pf_want = ps_any & ~pf_busy & pf_room & ~cb_req;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ps_v <= '0;
      ps_c <= '0;
      ps_exp <= '0;
      ps_nxt <= '0;
      ps_rr <= '0;
      pf_sq <= '0;
      pf_busy <= 1'b0;
      pf_f4 <= 1'b0;
      tch_v <= '0;
      tch_l <= '0;
      pf_line <= '0;
      for (int k = 0; k < PS_N; k++) ps_pg[k] <= '0;
    end else begin
      for (int c = 0; c < NLP; c++) begin
        tch_v[c] <= m3_v[c] | ((c == 0) & i3.p_v);
        tch_l[c] <= cpa[c][PAW-1:6];
      end
      // one probe at a time; its result is known one cycle after i3
      pf_f4 <= i3.f_v & (cst != CB_RES);
      if (cst == CB_IDLE && cb_ok) pf_line <= cb_line;
      else if (is_op.f_v && cst != CB_PRB) begin
        pf_busy <= 1'b1;
        pf_sq   <= pf_s;
        pf_line <= {ps_pg[pf_s], ps_nxt[pf_s][5:0]};
      end else if (pf_f4) pf_busy <= 1'b0;
      if (pf_f4 && (!pq_v || q_match || pf_alloc) && ps_nxt[pf_sq][5:0] == pf_line[11:6])
        ps_nxt[pf_sq] <= ps_nxt[pf_sq] + 7'd1;
      for (int k = 0; k < PS_N; k++)
      if (ps_hit[k]) begin
        ps_c[k]   <= 1'b1;
        ps_exp[k] <= ps_exp[k] + 7'd1;
        if (!ps_c[k] || ps_nxt[k] == ps_exp[k]) ps_nxt[k] <= ps_exp[k] + 7'd1;
      end
      if (ev_miss && !(|ps_hit)) begin
        ps_v[ps_rr] <= 1'b1;
        ps_c[ps_rr] <= 1'b0;
        ps_pg[ps_rr] <= q_pa[PAW-1:12];
        ps_exp[ps_rr] <= 7'(q_pa[11:6]) + 7'd1;
        ps_nxt[ps_rr] <= 7'(q_pa[11:6]) + 7'd1;
        ps_rr <= ps_rr + 1'b1;
      end
    end
  end

  // ps_pf[k][j]: the prefetcher has requested line ps_exp + j of stream k.  A line that was in the cache already does not count.
  logic [PS_N-1:0][PS_DEG-1:0] ps_pf;
  logic [PS_N-1:0] ps_use;
  always_comb for (int k = 0; k < PS_N; k++) ps_use[k] = ps_hit[k] & ps_pf[k][0];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ps_pf <= '0;
    else
      for (int k = 0; k < PS_N; k++) begin
        logic [PS_DEG:0] n;
        n = {1'b0, ps_pf[k]};
        if (pf_alloc && pf_sq == PS_W'(k) && ps_nxt[k][5:0] == pf_line[11:6])
          n = n | ((PS_DEG + 1)'(1) << 7'(ps_nxt[k] - ps_exp[k]));
        if (ps_hit[k]) n = n >> 1;
        if (ev_miss && !(|ps_hit) && ps_rr == PS_W'(k)) n = '0;
        ps_pf[k] <= n[PS_DEG-1:0];
      end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ev_dc <= '0;
    else
      ev_dc <= '{
          ms: ms_v,
          miss_st: ev_miss & wq_v,
          full: q_v & mq_full,
          pf: pf_alloc,
          pf_use: ps_use,
          sb_join: enq_v & enq_rdy & emany & SB_ON,
          evb_full: &ev_v
      };

  // line fill requests: must not overtake the write-back of the same line
  logic           rq_v;
  logic [MSW-1:0] rq_m;
  always_comb begin
    rq_v = 1'b0;
    rq_m = '0;
    for (int k = NMSHR - 1; k >= 0; k--)
    if (mst[k] == MS_REQ && mdep[k] == '0) begin
      rq_v = 1'b1;
      rq_m = MSW'(k);
    end
  end
  assign ar_valid = rq_v;
  assign ar_id    = rq_m;
  assign ar_addr  = {mline[rq_m], mptr[rq_m], 4'b0};

  // ============================================================== fill engine
  // A line takes the way with the same low tag bits if there is one, or else a free way, or else the one that the PLRU tree
  // points to.  All that is known about the set is read into registers first (rv ... rt), in FE_TAG.  In FE_PICK they are read
  // again in every cycle, together with the changes that the arrays take at the same time, so they always hold what the arrays
  // hold.  The choice starts with registers, and it does not matter that a set has many ways.
  logic fr_v;
  logic [MSW-1:0] fr_m;
  logic [SET_W-1:0] pset_n;
  logic [15:0] psel;  // pset, see pre
  logic [PAW-1:6] fa_r;
  assign fa_r = mline[fr_m];
  logic pdirty, cany, ev_free, scan_ev;
  logic perr, pwait;
  logic [PTG_W-1:0] ptag;  // low tag bits of the line in MSHR fm
  logic [W-1:0] psm;  // way that has them already.  One cycle old: see FE_TAG and pwait
  logic [W-1:0] pown;  // way with a line that a store still needs, see wown.  As old as psm
  logic pkeep;
  logic [W-1:0] pev;  // way with a line that cbo.clean is still writing.  As old as psm
  logic [W-1:0] rv, rd;  // valid, dirty
  logic [W-1:0] rp;  // PLRU tree
  logic [W-1:0][PTG_W-1:0] rt;  // low tag bits
  logic [W-1:0] ar_v, ar_d, ar_p;  // the same, as the arrays have them
  logic [W-1:0][PTG_W-1:0] ar_t;
  logic [W-1:0] rp_n;
  logic rhold;
  logic [W-1:0] cvic;  // way with a dirty line, for FENCE.I
  logic [KEY_W-1:0] xkey;  // the line that goes to an evict buffer
  logic [NLP-1:0] uv;  // PLRU updates, see below
  logic [NLP-1:0][SET_W-1:0] us;
  logic [NLP-1:0][W-1:0] un, ud;
  always_comb begin
    logic [SETS-1:0] r;
    r = row(psel);
    ar_p = '0;
    for (int s = 0; s < SETS; s++) ar_p |= {W{r[s]}} & plru[s];
    for (int w = 0; w < W; w++) begin
      logic [PTG_W+1:0] q;
      q = '0;
      for (int s = 0; s < SETS; s++)
      q |= {(PTG_W + 2) {r[s]}} & {val[w][s], dirty[w][s], ptg[w][s]};
      {ar_v[w], ar_d[w], ar_t[w]} = q;
    end
    rp_n = ar_p;
    for (int c = 0; c < NLP; c++) if (uv[c] && us[c] == pset) rp_n = (rp_n & ~un[c]) | ud[c];
  end
  always_ff @(posedge clk) begin
    for (int w = 0; w < W; w++) begin
      logic [WB_N-1:0] t;
      logic [ NEV-1:0] u;
      psm[w] <= ar_v[w] & (ar_t[w] == ptag);
      // the ways of these lines are known, so nobody has to look for their tags
      for (int e = 0; e < WB_N; e++) t[e] = wown[e] & (wset[e] == pset) & (wway[e] == WW'(w));
      pown[w] <= |t;
      for (int k = 0; k < NEV; k++)
      u[k] = ev_v[k] & ev_st[k] & (ev_key[k][SET_W-1:0] == pset) & (ev_wy[k] == WW'(w));
      pev[w] <= |u;
    end
    if (!rhold) begin
      rv <= ar_v | ({W{t_we & (i1.set == pset)}} & i1_wo);
      // FE_IDLE: the first cycle of FE_CSCAN has no set yet and goes on
      rd <= (ar_d | ({W{i0.w_v & (wa_0[11:6] == pset)}} & i0_wo)) & {W{fst != FE_IDLE}};
      rp <= rp_n;
      rt <= ar_t;
    end
  end
  always_comb begin
    fr_v = 1'b0;
    fr_m = '0;
    for (int k = NMSHR - 1; k >= 0; k--)
    if (mst[k] == MS_FULL) begin
      fr_v = 1'b1;
      fr_m = MSW'(k);
    end
  end
  always_comb begin
    logic [W-1:0] ok, dt, x;
    logic any;
    logic [PTG_W-1:0] xt;
    ev_free = ~ev_v[evh];
    dt = rv & rd;
    any = |psm;
    for (int w = 0; w < W; w++) begin
      logic f, l;
      f = ~rv[w];  // the lowest way that is free
      for (int v = 0; v < w; v++) f &= rv[v];
      l = &rv;
      for (int n = 0; n < WW; n++) l &= rp[(1<<n)|(w>>(WW-n))] == 1'(w >> (WW - 1 - n));
      vic[w] = psm[w] | (~any & (f | l));  // two lines with the same low tag bits cannot stay together
      // pev: the line may have been written back by cbo.clean, which keeps it, and a store has changed it since.  The bus does
      // not keep the order of two writes with different IDs, so the first one has to end before the line goes again.
      ok[w] = ~pown[w] & (~dt[w] | (ev_free & ~pev[w]));
      cvic[w] = dt[w] & ~(|(dt >> (w + 1)));
    end
    pdirty = |(vic & dt);
    pkeep = |(vic & pown);
    cany = |dt;
    scan_ev = (fst == FE_CSCAN) & ~i0.w_v & cany & ev_free;  // dirty bits are final without i0.w_v
    perr = merr[fm];
    // the previous fill of this set updates valid and PLRU state only when it
    // leaves the array pipeline
    // and a store marks its line dirty one cycle after it was scheduled
    pwait = ((i0.fill | i1.fill | i2.fill | i3.fill | uv[0]) & (pset == fset)) | i0.w_v;
    evict_now = (fst == FE_PICK) & ~perr & ~pwait & (|(vic & ok));
    evict_go = evict_now & pdirty;
    x = (fst == FE_CSCAN) ? cvic : vic;
    xt = '0;
    for (int w = 0; w < W; w++) xt |= {PTG_W{x[w]}} & rt[w];
    xkey = {xt, (fst == FE_CSCAN) ? fset : pset};
  end
  // In the cycle of evict_q the registers still hold the set as it was
  always_comb begin
    logic [PTG_W:0] t;
    t = '0;
    for (int w = 0; w < W; w++) t |= {(PTG_W + 1) {fway == WW'(w)}} & {rv[w], rt[w]};
    rsv_out = evict_q & (t == {1'b1, rsv_line[12+:PTG_W]}) & (fset == rsv_line[11:6]);
  end
  always_comb begin
    // FENCE.I looks at one set in each cycle: the registers have the set fset while the next one, pset, is read.  A set with a
    // dirty line stays there until the line is read, and is read once more behind it: it can have others.
    rhold = (fst == FE_CSCAN) ? i0.w_v | cany : (fst == FE_CEV) & (fcnt == 2'd3);
    case (fst)
      FE_IDLE:  pset_n = fr_v ? fa_r[11:6] : '0;
      FE_CSCAN: pset_n = (i0.w_v | cany) ? fset : pset + 1'b1;
      FE_CEV:   pset_n = (fcnt == 2'd3) ? fset + 1'b1 : fset;
      default:  pset_n = pset;
    endcase
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) pick_w <= 1'b0;
    else pick_w <= (fst == FE_PICK) & ~perr & ~pwait & pdirty & ~ev_free;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fst <= FE_IDLE;
      fm <= '0;
      pset <= '0;
      psel <= '0;
      ptag <= '0;
      fset <= '0;
      fway <= '0;
      fcnt <= '0;
      feb <= '0;
      wkeep <= 1'b0;
      evict_q <= 1'b0;
      clean_done <= 1'b0;
    end else begin
      clean_done <= 1'b0;
      evict_q <= evict_now;
      pset <= pset_n;
      psel <= pre(pset_n);
      case (fst)
        FE_IDLE:
        if (cst != CB_IDLE) begin
          if (!cb_zero) begin  // pwait still needs the set of the last fill
            fset <= pf_line[11:6];
            fway <= cb_way;
            feb  <= evh;
            fcnt <= '0;
          end
          if (cb_ev) fst <= FE_CEV;
        end else if (fr_v) begin
          fst  <= FE_TAG;
          fm   <= fr_m;
          ptag <= fa_r[12+:PTG_W];
        end else if (clean_req && !clean_done && !(i0.fill | i1.fill)) begin  // a line of zeros is not dirty yet
          fst  <= FE_CSCAN;
          fset <= '0;
        end
        FE_TAG: fst <= FE_PICK;
        FE_PICK:
        if (perr) fst <= FE_IDLE;
        else if (evict_now) begin
          fst   <= pdirty ? FE_EV : FE_FILL;
          wkeep <= 1'b0;
          fcnt  <= '0;
          fset  <= pset;
          fway  <= enc(vic);
          feb   <= evh;
        end else if (pkeep) begin  // no store is written during FE_PICK: leave, and try again
          fst   <= FE_IDLE;
          wkeep <= 1'b1;
        end
        FE_EV:
        if (arr_gnt && cst != CB_PRB) begin
          fcnt <= fcnt + 1'b1;
          if (fcnt == 2'd3) fst <= FE_FILL;
        end
        FE_FILL:
        if (arr_gnt && cst != CB_PRB) begin
          fcnt <= fcnt + 1'b1;
          if (fcnt == 2'd3) fst <= FE_IDLE;
        end
        FE_CSCAN:
        if (i0.w_v | cany) begin
          if (scan_ev) begin
            fst  <= FE_CEV;
            fway <= enc(cvic);
            feb  <= evh;
            fcnt <= '0;
          end
        end else begin
          fset <= pset;
          if (&fset) fst <= FE_CWAIT;
        end
        FE_CEV:
        if (arr_gnt) begin
          fcnt <= fcnt + 1'b1;
          if (fcnt == 2'd3) fst <= (cst == CB_EV) ? FE_IDLE : FE_CSCAN;
        end
        default:
        if (ev_v == '0) begin
          fst <= FE_IDLE;
          clean_done <= 1'b1;
        end
      endcase
    end
  end
`ifndef SYNTHESIS
  // The registers against the arrays: the same choice without them.
  always_ff @(posedge clk)
    if (rst_n && fst == FE_PICK) begin
      logic [WW-1:0] x;
      logic [  WW:0] n;
      n = 1;
      for (int l = 0; l < WW; l++) n = {n[WW-1:0], plru[pset][n[WW-1:0]]};
      x = n[WW-1:0];
      for (int w = W - 1; w >= 0; w--) if (!val[w][pset]) x = WW'(w);
      for (int w = 0; w < W; w++) if (psm[w]) x = WW'(w);
      a_vic :
      assert (vic == oh(x) && (pwait || (pdirty == (val[x][pset] & dirty[x][pset]))))
      else $error("wrong victim");
    end
  // FENCE.I asks for the scan when all stores have been written, and none follows before its end: one that is written now could make a
  // line dirty that the scan has already passed.
  always_ff @(posedge clk)
    if (rst_n && (fst == FE_CSCAN || fst == FE_CWAIT))
      a_scan :
      assert (wb_empty && !i0.w_v && !i1.w_v)
      else $error("a store is written while FENCE.I looks for dirty lines");
`endif

  // ======================================================= operation on a line
  // It begins when the line is on its way neither in nor out: a fill that was requested before may bring old data, and
  // the memory gets a line from an evict buffer some time later.  A miss that comes afterwards reads the memory after the
  // operation has begun, which is as good as after its end.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) cb_ok <= 1'b0;
    else begin
      logic x;
      x = cb_req & ~cb_done & (cst == CB_IDLE) & ((fst == FE_IDLE) | cbz_par) & ~pf_busy;
      x &= ~(i0.fill & ~(cb_zero & i0.set != cb_line[11:6])) & ~(i1.fill & ~(cb_zero & i1.set != cb_line[11:6]));
      x &= ~(i2.fill & ~(cb_zero & i2.set != cb_line[11:6])) & ~(i3.fill & ~(cb_zero & i3.set != cb_line[11:6]));
      for (int k = 0; k < NMSHR; k++) x &= ~(ms_v[k] & (mline[k] == cb_line));
      for (int k = 0; k < NEV; k++) x &= ~(ev_v[k] & (ev_key[k] == cb_line[6+:KEY_W]));
      cb_ok <= x;
    end
  assign cbz_par = cb_zero & (pset != cb_line[11:6]) & (fst == FE_TAG || fst == FE_PICK || fst == FE_EV || fst == FE_FILL);
  logic cb_dir;
  assign cb_dir = dirty[cb_way][pf_line[11:6]] & cb_wr;
  assign cb_ev  = (cst == CB_ACT) & cb_hit & cb_dir & ev_free;
  assign cb_end = (cst == CB_ACT) & (cb_zero ? cbz_go : (~cb_hit | ~cb_dir | ev_free));
  // A page walk may have missed the line since it was probed, or taken the last miss register: do it again, behind its fill.
  logic cbz_ms, cbz_new;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cbz_ms  <= 1'b0;
      cbz_new <= 1'b0;
    end else begin
      logic x;
      x = 1'b0;
      for (int k = 0; k < NMSHR; k++) x |= ms_v[k] & (mline[k] == cb_line);
      cbz_ms  <= x;
      cbz_new <= ev_miss | pf_alloc;
    end
  assign cbz_again = (cst == CB_ACT) & cb_zero & (cbz_ms | ~q_free);
  assign cbz_go    = (cst == CB_ACT) & cb_zero & ~cbz_ms & ~cbz_new & q_free & ~q_v & ~pq_v;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cst <= CB_IDLE;
      cb_hit <= 1'b0;
      cb_way <= '0;
      cb_done <= 1'b0;
    end else begin
      cb_done <= 1'b0;
      case (cst)
        CB_IDLE: if (cb_ok & ((fst == FE_IDLE) ? ~fr_v : cbz_par)) cst <= CB_PRB;
        CB_PRB:  if (arr_gnt) cst <= CB_RES;
        CB_RES:
        if (i3.f_v) begin
          cst <= CB_ACT;
          cb_hit <= |ht[0];
          cb_way <= enc(hw[0]);
        end
        CB_ACT:
        if (cbz_again) cst <= CB_IDLE;
        else if (cb_end) begin
          cst <= cb_ev ? CB_EV : CB_IDLE;
          cb_done <= ~cb_ev;
        end
        default:
        if (arr_gnt && fcnt == 2'd3) begin
          cst <= CB_IDLE;
          cb_done <= 1'b1;
        end
      endcase
    end
`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (rst_n && cst != CB_IDLE)
      a_cb :
      assert (wb_empty && cb_line == pf_line && !clean_req && (fst == FE_IDLE || cst == CB_EV || cbz_par))
      else $error("operation on a line: not alone");
  always_ff @(posedge clk)
    for (int k = 1; k < NMSHR; k++)
      for (int j = 0; j < k; j++)
        if (rst_n && ms_v[k] && ms_v[j])
          a_two :
          assert (mline[k] != mline[j])
          else $error("a line has two miss registers");
`endif

  // ================================================== valid / dirty / PLRU
  // All changes come from registers.  A line that leaves goes one cycle late: evict_q, cb_q; fset, fway, pf_line and cb_way
  // still have it then.
  logic [NLP-1:0][W-1:0] uo;  // way that has been used, one-hot
  logic [W-1:0][SETS-1:0] v_clr, v_set, d_clr, d_set;
  logic scan_q, cb_q, cbi_q;
  always_comb begin
    for (int w = 0; w < W; w++) begin
      logic [SETS-1:0] fs, cs;
      fs = {SETS{fway == WW'(w)}} & (SETS'(1) << fset);
      cs = {SETS{cb_way == WW'(w)}} & (SETS'(1) << pf_line[11:6]);
      v_clr[w] = ({SETS{evict_q}} & fs) | ({SETS{cbi_q}} & cs);
      d_clr[w] = ({SETS{evict_q | scan_q}} & fs) | ({SETS{cb_q}} & cs);
      v_set[w] = {SETS{t_we & i1_wo[w]}} & (SETS'(1) << i1.set);
      d_set[w] = ({SETS{mz[i1.m]}} & v_set[w]) | ({SETS{i0.w_v & i0_wo[w]}} & (SETS'(1) << wa_0[11:6]));
    end
    // nodes of the tree above the way: they have to point to the other half
    un = '0;
    ud = '0;
    for (int c = 0; c < NLP; c++)
    for (int n = 0; n < WW; n++)
    for (int w = 0; w < W; w++) begin
      un[c][(1<<n)|(w>>(WW-n))] |= uo[c][w];
      ud[c][(1<<n)|(w>>(WW-n))] |= uo[c][w] & ~1'(w >> (WW - 1 - n));
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      val   <= '0;
      dirty <= '0;
      for (int w = 0; w < W; w++) ptg[w] <= '0;
      plru <= '0;
      scan_q <= 1'b0;
      cb_q <= 1'b0;
      cbi_q <= 1'b0;
      uv <= '0;
      uo <= '0;
      us <= '0;
    end else begin
      scan_q <= scan_ev;
      cb_q <= cb_end & cb_hit;
      cbi_q <= cb_end & cb_hit & cb_inv;
      val <= (val & ~v_clr) | v_set;
      dirty <= (dirty & ~d_clr) | d_set;
      if (t_we) ptg[i1.way][i1.set] <= fa_1[12+:PTG_W];
      for (int c = 0; c < NLP; c++) begin
        uv[c] <= m3_v[c] & (|ht[c]);
        uo[c] <= hw[c];
        us[c] <= cpa[c][11:6];
      end
      if (i3.p_v & (|ht[0])) uv[0] <= 1'b1;
      if (i3.fill) begin
        uv[0] <= i3.last;
        uo[0] <= oh(i3.way);
        us[0] <= i3.set;
      end
      for (int s = 0; s < SETS; s++) begin
        logic [W-1:0] p;
        p = plru[s];
        for (int c = 0; c < NLP; c++) if (uv[c] && us[c] == SET_W'(s)) p = (p & ~un[c]) | ud[c];
        plru[s] <= p;
      end
    end
  end

  // ==================================================================== MSHRs
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int k = 0; k < NMSHR; k++) begin
        mst[k]   <= MS_FREE;
        mline[k] <= '0;
        mtmr[k]  <= '0;
      end
      mbeat <= '0;
      mptr  <= '0;
      merr  <= '0;
      mz    <= '0;
      mdep  <= '0;
    end else begin
      if (b_valid) for (int k = 0; k < NMSHR; k++) mdep[k][b_id] <= 1'b0;
      if (ev_miss | pf_alloc) begin
        for (int e = 0; e < NEV; e++)
        mdep[q_fid][e] <= ev_v[e] & (ev_key[e] == q_pa[6+:KEY_W]) & ~(b_valid & (b_id == EVW'(e)));
        mst[q_fid]   <= MS_REQ;
        mline[q_fid] <= q_pa[PAW-1:6];
        mptr[q_fid]  <= q_pa[5:4];
        mbeat[q_fid] <= '0;
        merr[q_fid]  <= 1'b0;
        mz[q_fid]    <= 1'b0;
      end
      if (cbz_go) begin
        mst[q_fid]   <= MS_FULL;
        mline[q_fid] <= pf_line;
        mbeat[q_fid] <= '1;
        merr[q_fid]  <= 1'b0;
        mz[q_fid]    <= 1'b1;
      end
      if (ar_valid && ar_ready) mst[rq_m] <= MS_WAIT;
      if (r_valid) begin
        mbeat[r_id][mptr[r_id]] <= 1'b1;
        mptr[r_id] <= mptr[r_id] + 1'b1;
        if (r_err) merr[r_id] <= 1'b1;
        if (r_last) mst[r_id] <= MS_FULL;
      end
      if (fst == FE_PICK) begin
        if (perr) begin
          mst[fm]  <= MS_ERR;
          mtmr[fm] <= '1;
        end else if (evict_now) mst[fm] <= MS_INST;
      end
      // the MSHR stays visible until every lookup that raced with the array
      // update has passed M3
      if (i2.fill & i2.last) mst[i2.m] <= MS_FREE;
      for (int k = 0; k < NMSHR; k++)
      if (mst[k] == MS_ERR) begin
        mtmr[k] <= mtmr[k] - 1'b1;
        if (mtmr[k] == '0) mst[k] <= MS_FREE;
      end
    end
  end
  always_ff @(posedge clk)
    for (int k = 0; k < NMSHR; k++)
      for (int b = 0; b < 4; b++)
        if ((r_valid && r_id == MSW'(k) && mptr[k] == 2'(b)) || (cbz_go && q_fid == MSW'(k)))
          mdat[k][b] <= r_data & {128{ms_v[k]}};  // zeros for one that is free until now

  // ============================================================= write buffer
  logic [WB_N-1:0] em;
  logic embusy, efree;
  logic [WB_W-1:0] emi, eix;
  always_comb begin
    emany = 1'b0;
    embusy = 1'b0;
    efree = 1'b0;
    emi = '0;
    efi = '0;
    for (int e = WB_N - 1; e >= 0; e--) begin
      em[e] = wv[e] & (wadr[e] == enq_pa[PAW-1:4]);
      if (em[e]) begin
        emany = 1'b1;
        emi   = WB_W'(e);
        // the array write reads mask and data in i1: a store that arrives before
        // that is still merged, one that arrives in i1 or i2 has to wait or joins
        if ((i1.w_v && i1.w_e == WB_W'(e)) || (i2.w_v && i2.w_e == WB_W'(e))) embusy = 1'b1;
      end
      if (!wv[e]) begin
        efree = 1'b1;
        efi   = WB_W'(e);
      end
    end
    enq_rdy = (emany & SB_ON) ? (WJOIN | ~embusy) : efree;
    eix     = emany ? emi : efi;
  end
  logic [WB_N-1:0] wlv;  // the line of this entry is the one that the fill engine would like to remove
  always_comb for (int e = 0; e < WB_N; e++) wlv[e] = (wset[e] == pset) & (|(vic & oh(wway[e])));
  if (WJOIN) begin : g_join
    assign wjb = wjv | (enq_v & i2.w_v & em[i2.w_e]);
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        wjv <= 1'b0;
        wjm <= '0;
        wjl <= 1'b0;
      end else begin
        wjv <= enq_v & i1.w_v & em[i1.w_e];
        for (int b = 0; b < 16; b++)
        wjm[b] <= enq_v & i1.w_v & em[i1.w_e] & (enq_pa[3] == b[3]) & enq_mask[b[2:0]];
        wjl <= evict_now & i1.w_v & wlv[i1.w_e];
      end
  end else begin : g_wait
    assign wjb = 1'b0;
    assign wjv = 1'b0;
    assign wjm = '0;
    assign wjl = 1'b0;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int e = 0; e < WB_N; e++) begin
        wst[e]  <= W_IDLE;
        wmsk[e] <= '0;
        wway[e] <= '0;
        wmid[e] <= '0;
      end
      wown  <= '0;
      wlast <= '0;
      widle <= '0;
    end else begin
      widle <= (enq_v && enq_rdy) ? '0 : (widle == 4'd15) ? widle : widle + 1'b1;
      for (int e = 0; e < WB_N; e++)
      case (wst[e])
        W_WAITM:
        if (!ms_v[wmid[e]]) begin  // the last beat of the line is in i3
          wst[e]  <= W_VALID;
          wown[e] <= 1'b1;
          wway[e] <= i3.way;
        end
        W_FULL:  if (!ms_full) wst[e] <= W_VALID;
        W_HIT:   if (evict_now && wlv[e]) wst[e] <= W_VALID;
        default: ;
      endcase
      if (is_op.p_v) wst[is_op.p_e] <= W_PROBE;
      if (is_op.w_v) begin
        wst[is_op.w_e]  <= W_WRITE;
        wown[is_op.w_e] <= 1'b0;
      end
      if (i3.p_v) begin
        if (p_hit) begin
          wst[i3.p_e]  <= W_HIT;
          wway[i3.p_e] <= enc(hw[0]);
        end else if (|ht[0]) wst[i3.p_e] <= W_VALID;  // lost the line meanwhile
        // miss: decided in the next cycle
      end
      if (wq_v) begin
        wst[wq_e]  <= mq_full ? W_FULL : W_WAITM;
        wmid[wq_e] <= mq_id;
        wown[wq_e] <= 1'b0;  // only after a bus error: the line has not come
      end
      if (i2.w_v) begin
        if (!wjb) wst[i2.w_e] <= W_IDLE;
        else if (wjl || (evict_now && wlv[i2.w_e])) wst[i2.w_e] <= W_VALID;
        else wst[i2.w_e] <= W_HIT;
        wmsk[i2.w_e] <= wjm;  // and the bytes of this cycle, see below
      end
      if (enq_v && enq_rdy) begin
        if (!emany) wst[eix] <= W_VALID;
        wlast <= eix;
        for (int b = 0; b < 8; b++) if (enq_mask[b]) wmsk[eix][{enq_pa[3], 3'(b)}] <= 1'b1;
      end
      // The bus cannot deliver the line: these stores have been committed long ago and are lost.  Trying again would
      // block the write buffer, and with it every fence, for ever.
      for (int e = 0; e < WB_N; e++)
      if (wst[e] == W_WAITM && mst[wmid[e]] == MS_ERR) begin
        wst[e]  <= W_IDLE;
        wmsk[e] <= '0;
      end
    end
  end
`ifndef SYNTHESIS
  logic [WB_N-1:0] wbad;  // after a bus error: the entry has waited for a line that has not come, and wown is wrong until it is probed again
  always_ff @(posedge clk) begin
    for (int e = 0; e < WB_N; e++)
    if (wst[e] == W_WAITM && !ms_v[wmid[e]]) wbad[e] <= merr[wmid[e]];
    if (rst_n && evict_now)
      for (int e = 0; e < WB_N; e++)
      for (int w = 0; w < W; w++)
      if (vic[w] && wown[e] && !wbad[e] && wset[e] == pset)
        a_own :  // the way it has got, or the line in another way; a way that is free may still have the tag of this line
        assert (wway[e] != WW'(w) && !(val[w][pset] && ptg[w][pset] == wadr[e][12+:PTG_W]))
        else $error("a line leaves the cache before the store that has waited for it");
  end
`endif
  always_ff @(posedge clk)
    if (enq_v && enq_rdy) begin
      wadr[eix] <= enq_pa[PAW-1:4];
      for (int b = 0; b < 8; b++)
      if (enq_mask[b]) wdat[eix][{enq_pa[3], 3'(b), 3'b0}+:8] <= enq_data[b*8+:8];
    end

  // ============================================================ evict buffers
  logic [EVW-1:0] wk;
  logic w_act;
  logic [1:0] wbt;
  assign aw_valid = ev_v[eva] & (&ev_got[eva]) & ~ev_aw[eva] & ~w_act;
  assign aw_id    = eva;
  assign aw_addr  = {ev_tag[eva], ev_key[eva], 6'b0};
  assign w_valid  = w_act;
  assign w_data   = ev_dat[wk][wbt];
  assign w_last   = (wbt == 2'd3);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ev_v <= '0;
      ev_aw <= '0;
      ev_got <= '0;
      ev_cb <= '0;
      ev_key <= '0;
      evh <= '0;
      eva <= '0;
      cb_busy <= 1'b0;
      w_act <= 1'b0;
      wk <= '0;
      wbt <= '0;
      ev_tag <= '0;
      ev_st <= '0;
      ev_wy <= '0;
    end else begin
      cb_busy <= |(ev_v & ev_cb);
      if (evict_go | scan_ev | cb_ev) begin
        ev_cb[evh] <= cb_ev;
        ev_v[evh] <= 1'b1;
        ev_aw[evh] <= 1'b0;
        ev_got[evh] <= '0;
        ev_key[evh] <= cb_ev ? pf_line[6+:KEY_W] : xkey;
        ev_st[evh] <= cb_ev & ~cb_inv;
        ev_wy[evh] <= cb_way;
        evh <= evh + 1'b1;
      end
      if (i3.ev) begin
        ev_got[i3.eb][i3.beat] <= 1'b1;
        if (i3.first) ev_tag[i3.eb] <= tq[0][i3.way][DTG_W-1-:UTG_W];
      end
      if (aw_valid && aw_ready) begin
        ev_aw[eva] <= 1'b1;
        eva <= eva + 1'b1;
        w_act <= 1'b1;
        wk <= eva;
        wbt <= '0;
      end
      if (w_valid && w_ready) begin
        wbt <= wbt + 1'b1;
        if (w_last) w_act <= 1'b0;
      end
      if (b_valid) ev_v[b_id] <= 1'b0;
    end
  end
  always_ff @(posedge clk) if (i3.ev) ev_dat[i3.eb][i3.beat] <= dq[0][i3.way];
`ifndef SYNTHESIS
  // the rules of the bus that the core has to keep on its own
  always_ff @(posedge clk)
    if (rst_n) begin
      if (aw_valid)
        for (int k = 0; k < NEV; k++)
        if (k != int'(eva))
          a_ww :
          assert (!(ev_v[k] && ev_aw[k] && ev_tag[k] == ev_tag[eva] && ev_key[k] == ev_key[eva]))
          else $error("two writes of a line are open");
      // from the cycle on in which the address of an evict buffer is known; a request that has left before is in MS_WAIT by then
      for (int k = 0; k < NMSHR; k++)
      for (int e = 0; e < NEV; e++)
      if (ms_v[k] && ev_v[e] && ev_got[e][0] && mline[k] == {ev_tag[e], ev_key[e]})
        a_rw :
        assert (mst[k] == MS_REQ && mdep[k][e])
        else $error("a line is read before its write has ended");
      if (i3.ev && i3.first)
        a_key :
        assert (ev_key[i3.eb] == {ptg[i3.way][i3.set], i3.set})
        else $error("wrong key of an evict buffer");
    end
`endif
endmodule
