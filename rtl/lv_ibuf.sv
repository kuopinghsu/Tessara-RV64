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
// lv_ibuf : instruction buffer between fetch (F2) and decode (D)
//
// A circular queue of halfwords plus one record per fetch, which has the address and the branch
// prediction that all instructions of the fetch share.  Up to 8*FSB halfwords are pushed and up to
// DW instructions (of 1 or 2 halfwords) are popped per cycle, across fetches and across
// predicted-taken branches.
//
// The pop decides how far the read position moves and the next pop starts there, so this loop has
// no arithmetic: the 2*DW halfwords in view are marked by one-hot registers (win, rot) that only
// rotate, every halfword brings its valid bit and what the cut into instructions needs, and its
// address comes from the record of its fetch.  The number of halfwords (cnt) learns of a pop one
// cycle later (uq).
//
// A predicted branch that ends in the middle of an instruction is reported as bogus; lv_core then
// fetches again without a prediction.  A fetch with a fault is pushed as one halfword that carries
// the cause; if only the memory protection forbids it, which is known late, all its halfwords do
// (push_deny).
// ============================================================================
module lv_ibuf
  import lv_pkg::*;
#(
    localparam int unsigned NT = 2 * FSB,  // branches that can end a fetch
    localparam int unsigned L  = 8 * FSB,  // halfwords of a fetch
    localparam int unsigned V  = 2 * DW    // halfwords in view
) (
    input logic clk,
    input logic rst_n,
    input logic flush,
    // push (F2)
    output logic push_rdy,
    output logic push_near,  // low: push_rdy is not going to be set in the next cycle either
    input logic push_try,  // early: there is a fetch, push_v only comes with it and with push_rdy
    input logic push_v,
    input logic [L-1:0][15:0] push_data,
    input vpc_t push_pc,
    input logic push_two,  // the fetch has a second block of 16 bytes
    input  logic [NT:0]          push_sel,     // late, one-hot: the fetch ends with branch t (bit t+1), or at its end (bit 0)
    input logic [NT-1:0][PSW-1:0] push_off,  // position of the last halfword of these branches
    input bpmeta_t push_meta,
    input logic push_flt,  // the fetch is one halfword with a fault
    input logic push_deny,  // latest: every halfword of the fetch faults, their number stays
    input logic [4:0] push_cause,
    // pop (D)
    output logic [DW-1:0] o_v,  // each one only together with those before it
    output logic [DW-1:0][31:0] o_raw,
    output logic [DW-1:0] o_is32,
    output vpc_t [DW-1:0] o_pc,
    output logic [DW-1:0] o_flt,
    output logic [DW-1:0] o_flt2,  // fault belongs to second halfword
    output logic [DW-1:0][4:0] o_cause,
    output logic [DW-1:0] o_bogus,  // prediction marker inside the instruction
    output brinfo_t [DW-1:0] o_bi,
    input logic o_rdy  // all valid ones are taken
);
  typedef struct packed {
    logic              one;             // an instruction that starts here ends here: 16 bits, or cut off by a fault or prediction
    logic flt;  // fetch fault
    logic bad;  // fault, or the first half of an instruction with a prediction marker
    logic last;  // predicted-taken branch ends here
    logic eob;  // last halfword of its fetch
    logic [PSW-1:0] off;  // position in the fetch
    logic [IBM_N-1:0] blk;  // record of the fetch, one-hot
    logic [15:0] d;
  } hw_t;
  localparam int unsigned HW = $bits(hw_t);
  localparam int unsigned RW = IB_W - PSW;
  hw_t [IB_N-1:0] q;  // last, flt, bad and eob are only set in valid entries
  logic [IB_N-1:0] val;
  logic [IB_N-1:0] win;  // the V entries at the read position
  logic [V-1:0] rot;  // ... which of the V banks holds the first one
  bpmeta_t meta[0:IBM_N-1];
  logic [4:0] mcause[0:IBM_N-1];
  logic [FSB-1:0][VAW-5:0] mpc[0:IBM_N-1];
  logic [IB_W-1:0] tail;
  logic [IBM_N-1:0] mtail;  // next record, one-hot
  logic [IB_W:0] cnt;  // halfwords, those popped in the last cycle included
  logic [V:0] u, uq;  // halfwords popped now, in the last cycle; one-hot
  logic [IBM_W:0]           mcnt;  // fetches, those that ended in the last cycle included
  logic [  V-1:0]           eq;  // ends of fetches popped in the last cycle

  // ------------------------------------------------------------------- push
  // The prediction is known late: everything is prepared for all possible ends of the fetch.
  // All its halfwords are written, there is room for them; only those before the end become valid.
  logic [PSW-1:0]           push_start;
  logic [   NT:0]           psel;
  logic [   NT:0][   PSW:0] pcn;
  logic [   NT:0][  IB_W:0] cnn;
  logic [   NT:0][IB_W-1:0] tln;
  logic [IB_W:0] cnt_u, cnt_p;
  logic [IB_W-1:0] tail_p;
  logic le_rdy, le_near;
  assign push_start = PSW'(push_pc[3:1]);
  assign psel       = push_flt ? (NT + 1)'(1) : push_sel;
  always_comb begin
    pcn[0] = push_flt ? (PSW+1)'(1) : (push_two ? (PSW+1)'(L) : (PSW+1)'(8)) - {1'b0, push_start};
    for (int t = 0; t < NT; t++)
    pcn[t+1] = {1'b0, push_off[t]} - {1'b0, push_start} + (PSW + 1)'(1);
    cnt_u = cnt;
    for (int k = 1; k <= V; k++) if (uq[k]) cnt_u = cnt - (IB_W + 1)'(k);
    for (int i = 0; i <= NT; i++) begin
      cnn[i] = cnt_u + (IB_W + 1)'(pcn[i]);
      tln[i] = tail + IB_W'(pcn[i]);
    end
    le_rdy  = 1'b0;
    le_near = 1'b0;
    for (int k = 0; k <= V; k++) begin
      le_rdy |= uq[k] & (cnt <= (IB_W + 1)'(IB_N - L + k));
      le_near |= uq[k] & (cnt <= (IB_W + 1)'(IB_N - L + V + k));
    end
  end
  lv_aomux #(
      .N(NT + 1),
      .W(IB_W + 1)
  ) u_cnt (
      .sel(psel),
      .d  (cnn),
      .y  (cnt_p)
  );
  lv_aomux #(
      .N(NT + 1),
      .W(IB_W)
  ) u_tail (
      .sel(psel),
      .d  (tln),
      .y  (tail_p)
  );
  assign push_rdy  = le_rdy & (~mcnt[IBM_W] | (|eq));
  assign push_near = le_near;

  hw_t  [L-1:0]         pd;  // what goes into the lanes, an entry number modulo L
  logic [L-1:0]         pv;
  logic [L-1:0][RW-1:0] prow;
  always_comb
    for (int l = 0; l < L; l++) begin
      logic [PSW-1:0] k;
      logic [15:0]    x;
      k          = PSW'(l) - tail[PSW-1:0];
      prow[l]    = tail[IB_W-1:PSW] + RW'(PSW'(l) < tail[PSW-1:0]);
      pd[l].off  = push_start + k;
      x          = push_data[pd[l].off];
      pd[l].d    = x;
      pd[l].blk  = mtail;
      pv[l]      = 1'b0;
      pd[l].eob  = 1'b0;
      pd[l].last = 1'b0;
      for (int i = 0; i <= NT; i++) begin
        pv[l] |= psel[i] & ({1'b0, k} < pcn[i]);
        pd[l].eob |= psel[i] & ({1'b0, k} + (PSW + 1)'(1) == pcn[i]);
      end
      for (int t = 0; t < NT; t++)
      pd[l].last |= ~push_flt & push_sel[t+1] & (pd[l].off == push_off[t]);
      pd[l].flt = (push_flt & (k == '0)) | push_deny;
      pd[l].one = (~(&x[1:0]) | push_flt | pd[l].last) | push_deny;
      pd[l].bad = ((push_flt & (k == '0)) | ((&x[1:0]) & pd[l].last)) | push_deny;
    end

  // -------------------------------------------------------------------- pop
  hw_t  [V-1:0]       h;  // the next halfwords
  logic [V-1:0]       v;
  logic [V-1:0][HW:0] bk;
  for (genvar b = 0; b < V; b++) begin : g_bank
    logic [IB_N/V-1:0]       s;
    logic [IB_N/V-1:0][HW:0] x;
    logic [     V-1:0][HW:0] y;
    for (genvar r = 0; r < IB_N / V; r++) begin : g_r
      assign s[r] = win[V*r+b];
      assign x[r] = {val[V*r+b], q[V*r+b]};
    end
    for (genvar j = 0; j < V; j++) begin : g_j
      assign y[j] = bk[(j+b)%V];
    end
    lv_aomux #(
        .N(IB_N / V),
        .W(HW + 1)
    ) u_x (
        .sel(s),
        .d  (x),
        .y  (bk[b])
    );
    lv_aomux #(
        .N(V),
        .W(HW + 1)
    ) u_h (
        .sel(rot),
        .d  (y),
        .y  ({v[b], h[b]})
    );
  end

  // Every slot takes one or two halfwords behind the one before it.  If an instruction is cut off
  // there is none behind it, so the position of the next one only matters when "one" tells the length.
  logic [DW-1:0][V-1:0] fs, ls;  // first and last halfword of each slot, one-hot
  hw_t [DW-1:0] fh, lh;
  logic [V-1:0]         one;
  logic [V-1:0][HW-1:0] ha;
  logic [V-1:0][  15:0] hn;  // the halfword behind
  always_comb begin
    for (int j = 0; j < V; j++) begin
      one[j] = h[j].one;
      ha[j]  = h[j];
      hn[j]  = h[(j+1)%V].d;
    end
    fs = '0;
    ls = '0;
    fs[0][0] = 1'b1;
    for (int s = 0; s < DW; s++) begin
      ls[s] = (fs[s] & one) | V'((fs[s] & ~one) << 1);
      if (s + 1 < DW) fs[(s+1)%DW] = V'(ls[s] << 1);
    end
  end
  for (genvar s = 0; s < DW; s++) begin : g_slot
    logic [15:0] d2;
    lv_aomux #(
        .N(V),
        .W(HW)
    ) u_f (
        .sel(fs[s]),
        .d  (ha),
        .y  (fh[s])
    );
    lv_aomux #(
        .N(V),
        .W(HW)
    ) u_l (
        .sel(ls[s]),
        .d  (ha),
        .y  (lh[s])
    );
    lv_aomux #(
        .N(V),
        .W(16)
    ) u_n (
        .sel(fs[s]),
        .d  (hn),
        .y  (d2)
    );
    assign o_raw[s] = {d2, fh[s].d};
  end
  always_comb begin
    logic go;
    go = 1'b1;
    for (int s = 0; s < DW; s++) begin
      o_v[s]     = go & (|(ls[s] & v));
      go         = o_v[s] & ~(fh[s].one ? fh[s].bad : lh[s].flt);
      o_is32[s]  = &fh[s].d[1:0];
      // An instruction cut off by a (wrong) prediction has no second halfword: what
      // follows in the queue is the predicted target, whose fault is not its own.
      o_flt2[s]  = lh[s].flt & ~fh[s].flt;
      o_flt[s]   = lh[s].flt;
      o_bogus[s] = fh[s].bad & ~fh[s].flt;
    end
    u    = '0;
    u[0] = ~(o_rdy & o_v[0]);
    for (int s = 0; s < DW; s++)
    for (int k = 1; k <= V; k++)
    u[k] |= o_rdy & o_v[s] & ((s == DW - 1) | ~o_v[(s+1)%DW]) & ls[s][k-1];
  end

  // fetch records: the one of the first halfword has the address, the one of the last halfword the prediction
  function automatic brinfo_t mkbi(input bpmeta_t m, input logic tkn, input logic [PSW-1:0] p);
    brinfo_t       b;
    bpsub_t        x;
    logic    [2:0] o;
    logic          h0;
    x        = m.s[(FSB==2)&p[PSW-1]];
    o        = p[2:0];
    b.taken  = tkn;
    b.target = m.target;
    b.ghr    = m.ghr;
    b.hb     = m.hb;
    for (int t = 0; t < TG_N; t++) b.th[t] = x.tm[t] & (x.slot[t] == o);
    b.tc      = x.tc;
    b.tu      = x.tu;
    b.ras_ptr = m.ras_ptr;
    b.ras_top = m.ras_top;
    b.ctr     = x.ctr[o[2:1]];
    // Both ways can have the branch, when one entry is that of another program.  The prediction was that of way 0 then.
    h0        = x.btb_hit[0] & (x.btb_off[0] == o);
    b.btb_way = x.btb_hit[1] & (x.btb_off[1] == o) & ~h0;
    b.btb_hit = b.btb_way | h0;
    b.ty      = BT_COND;
    return b;
  endfunction
  for (genvar s = 0; s < DW; s++) begin : g_rec
    logic    [IBM_N-1:0][    FSB*(VAW-4)-1:0] pa;
    logic    [IBM_N-1:0][$bits(bpmeta_t)+4:0] ma;
    logic    [  FSB-1:0][            VAW-5:0] py;
    bpmeta_t                                  my;
    for (genvar i = 0; i < IBM_N; i++) begin : g_i
      assign pa[i] = mpc[i];
      assign ma[i] = {meta[i], mcause[i]};
    end
    lv_aomux #(
        .N(IBM_N),
        .W(FSB * (VAW - 4))
    ) u_pc (
        .sel(fh[s].blk),
        .d  (pa),
        .y  (py)
    );
    lv_aomux #(
        .N(IBM_N),
        .W($bits(bpmeta_t) + 5)
    ) u_m (
        .sel(lh[s].blk),
        .d  (ma),
        .y  ({my, o_cause[s]})
    );
    assign o_pc[s] = {py[(FSB==2)&fh[s].off[PSW-1]], fh[s].off[2:0], 1'b0};
    assign o_bi[s] = mkbi(my, lh[s].last, lh[s].off);
  end

  // the view moves on by u entries
  logic [V:0][IB_N-1:0] wn;
  logic [V:0][V-1:0]    rn;
  logic [IB_N-1:0] win_n, clr;
  logic [V-1:0] rot_n, gt, cb;
  always_comb begin
    for (int k = 0; k <= V; k++) begin
      for (int i = 0; i < IB_N; i++) wn[k][i] = win[(i+IB_N-k)%IB_N];
      for (int i = 0; i < V; i++) rn[k][i] = rot[(i+2*V-k)%V];
    end
    for (int j = 0; j < V; j++) begin  // halfword j is popped
      gt[j] = 1'b0;
      for (int k = j + 1; k <= V; k++) gt[j] |= u[k];
    end
    for (int b = 0; b < V; b++) begin
      cb[b] = 1'b0;
      for (int j = 0; j < V; j++) cb[b] |= rot[(b+V-j)%V] & gt[j];
    end
    for (int i = 0; i < IB_N; i++) clr[i] = win[i] & cb[i%V];
  end
  lv_aomux #(
      .N(V + 1),
      .W(IB_N)
  ) u_win (
      .sel(u),
      .d  (wn),
      .y  (win_n)
  );
  lv_aomux #(
      .N(V + 1),
      .W(V)
  ) u_rot (
      .sel(u),
      .d  (rn),
      .y  (rot_n)
  );

  localparam logic [IB_N-1:0] WIN0 = (IB_N'(1) << V) - IB_N'(1);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      win <= WIN0;
      rot <= V'(1);
      val <= '0;
      tail <= '0;
      mtail <= IBM_N'(1);
      cnt <= '0;
      uq <= (V + 1)'(1);
      mcnt <= '0;
      eq <= '0;
    end else if (flush) begin
      win <= WIN0;
      rot <= V'(1);
      val <= '0;
      tail <= '0;
      mtail <= IBM_N'(1);
      cnt <= '0;
      uq <= (V + 1)'(1);
      mcnt <= '0;
      eq <= '0;
    end else begin
      logic [IBM_W:0] ne;
      win <= win_n;
      rot <= rot_n;
      uq  <= u;
      cnt <= push_v ? cnt_p : cnt_u;
      ne = '0;
      for (int j = 0; j < V; j++) begin
        eq[j] <= gt[j] & h[j].eob;
        ne = ne + (IBM_W + 1)'(eq[j]);
      end
      mcnt <= mcnt + (IBM_W + 1)'(push_v) - ne;
      val  <= val & ~clr;
      if (push_v) begin
        tail  <= tail_p;
        mtail <= {mtail[IBM_N-2:0], mtail[IBM_N-1]};
        for (int l = 0; l < L; l++) if (pv[l]) val[{prow[l], PSW'(l)}] <= 1'b1;
      end
    end
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < IB_N; i++)
    if (clr[i]) begin
      q[i].last <= 1'b0;
      q[i].flt  <= 1'b0;
      q[i].bad  <= 1'b0;
      q[i].eob  <= 1'b0;
    end
    // push_v is late, and there is room for the fetch: its data are written without it.  They count when tail and val move on.
    // Entry by entry: a field of an entry with a variable number would become a shifter over the whole buffer.
    for (int unsigned i = 0; i < IB_N; i++)
    if (prow[i%L] == RW'(i / L)) begin
      if (push_v) begin
        q[i].last <= pd[i%L].last;
        q[i].flt  <= pd[i%L].flt;
        q[i].bad  <= pd[i%L].bad;
        q[i].eob  <= pd[i%L].eob;
      end
      if (push_try & push_rdy) begin
        q[i].one <= pd[i%L].one;
        q[i].off <= pd[i%L].off;
        q[i].blk <= pd[i%L].blk;
        q[i].d   <= pd[i%L].d;
      end
    end
    if (push_try & push_rdy) begin
      for (int i = 0; i < IBM_N; i++)
      if (mtail[i]) begin
        meta[i]   <= push_meta;
        mcause[i] <= push_cause;
        for (int b = 0; b < FSB; b++) mpc[i][b] <= {push_pc[VAW-1:6], push_pc[5:4] + 2'(b)};
      end
    end
  end
endmodule
