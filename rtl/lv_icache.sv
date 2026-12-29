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
// lv_icache : L1 instruction cache, 32 KiB, 8 ways, 64-byte lines, VIPT
//
// A fetch reads FSB blocks of 16 bytes from one line; with two of them the data arrays have two
// banks, for the even and the odd blocks.  The arrays are addressed in F0 and read in F1; F2
// compares the tags with the physical address and selects the way.
//
// Two fill buffers: one for the demand miss (critical beat first, streamed to the fetch pipe while
// it fills), the other for the next-line prefetch.  A complete line is used from its buffer until
// no fetch needs the arrays, or until a miss needs the buffer; then it is written to the way that
// the tree-PLRU chooses.  The number of ways, 4 KiB each, is an option (`LV_IC_WAYS).
//
// FENCE.I (inval) invalidates all lines.  A line with a bus error is given up after the fault, so
// that the next try asks the bus again.  The answer of the memory protection comes one cycle after
// the start of a miss, and f2_deny withdraws the request before it is on the bus.
// ============================================================================
module lv_icache
  import lv_pkg::*;
#(
    localparam int unsigned NT = 2 * FSB  // branches in a fetch block
) (
    input logic clk,
    input logic rst_n,
    input logic inval,  // FENCE.I
    // F0: array read
    input logic f0_fire,
    input logic f0_idle,  // no fetch wants the arrays in this cycle
    input logic [NT+3:0][7:0] f0_cix,  // address bits 11:4 of the candidates; what selects one of them, as in lv_frontend
    input logic rdv,
    input logic f2_ok,
    input logic [NT:0] f2_fix,
    input logic f1_go,
    output logic arr_busy,  // arrays used internally this cycle
    // F1 -> F2: tags and data are registered; the physical address is already compared with the fill buffers
    input logic f1_adv,
    input logic f1_cap,  // the tags read for F1 may be taken; always set with f1_adv
    input logic f1_dcap,  // the data may be taken: early, also set if F2 waits for a miss
    input logic [PAW-1:6] f1_pa,
    // F2: hit
    input logic f2_lookup,  // valid, translated, no fault
    input logic f2_nc,  // not cacheable: cannot hit, must not start a miss
    input  logic              f2_deny,          // the miss of the last cycle is not permitted: withdrawn before it gets to the bus
    input logic f2_kill,
    input logic [PAW-1:0] f2_pa,
    output logic f2_hit,
    output logic f2_err,
    output logic [FSB-1:0][127:0] f2_data,  // in the order of the program
    // AXI read channel
    output logic ar_valid,
    input logic ar_ready,
    output logic [PAW-1:0] ar_addr,
    output logic [FBW-1:0] ar_id,
    input logic r_valid,
    input logic [FBW-1:0] r_id,
    input logic [127:0] r_data,
    input logic r_err,
    input logic r_last,
    output logic ev_miss,
    output logic ev_pf,  // a line is requested in advance
    output logic ev_nobuf,  // a miss finds no free fill buffer
    // SRAM macros
    output ic_tag_req_t tag_req,
    input ic_tag_rd_t tag_rd,
    output ic_dat_req_t dat_req,
    input ic_dat_rd_t dat_rd
);
  localparam int unsigned W  = IC_WAYS;
  localparam int unsigned WW = $clog2(W);

  // --------------------------------------------------------------- fill buffers
  typedef enum logic [2:0] {
    FB_IDLE,
    FB_REQ,
    FB_FILL,
    FB_FULL,
    FB_DONE
  } fb_e;
  fb_e fst[0:NFB-1];
  typedef enum logic [1:0] {
    PF_IDLE,
    PF_READ,
    PF_CAP,
    PF_CHECK
  } pf_e;
  pf_e pfs;
  logic [NFB-1:0] fmatch;  // contents may be used
  logic [NFB-1:0] ferr;
  logic [NFB-1:0][3:0] fbeat;
  logic [NFB-1:0][1:0] fptr;
  logic [PAW-1:4] faddr[0:NFB-1];  // never faddr[i][a:b], see mline in lv_dcache.sv
  logic [3:0][127:0] fdata[0:NFB-1];
  logic [FBW-1:0] lastinst;
  logic [FBW-1:0] aidx;
  logic alloc, pf_alloc;
  logic cxl;
  logic [FBW-1:0] dem;  // buffer of the last demand miss

  // -------------------------------------------------------------------- arrays
  logic inst_v;  // a beat of a complete line is written
  logic [FBW-1:0] inst_b;
  logic [1:0] inst_c;  // ... which one; the last one also writes tag and valid bit
  logic inst_l;
  logic [PAW-1:4] fa_i;
  logic [NFB-1:0][PAW-1:6] fline;
  assign fa_i = faddr[inst_b];
  always_comb
    for (int k = 0; k < NFB; k++) begin
      logic [PAW-1:4] t;
      t = faddr[k];
      fline[k] = t[PAW-1:6];
    end
  logic             pf_rd;
  logic [  PAW-1:6] pf_line;
  logic [SET_W-1:0] aset;
  logic [    W-1:0] iway;
  logic [W-1:0][TAG_W-1:0] tag_q, pf_tag;  // tags read for F2, for the prefetch
  logic       [NFB-1:0]           f2_fm;  // address of this fill buffer matches
  ic_dat_rd_t                     f2_dq;  // [bank][way]
  logic       [  W-1:0][SETS-1:0] val;
  logic [W-1:0] val_q, f2_val, pf_val;
  logic [5:0] vset;  // set of the last read
  logic       rd_en;

  assign arr_busy = inst_v | pf_rd;
  assign rd_en    = f0_fire;
  // The next fetch address is late and has a long way to the memories.  Tags and each data bank select it on their own.
  logic [NT+3:0][SET_W-1:0] ct;
  logic [NT+3:0][FSB-1:0][SET_W+1-FSW:0] cd;
  always_comb
    for (int i = 0; i < NT + 4; i++) begin
      logic [7:0] c;
      c     = f0_cix[i];
      ct[i] = c[7:2];
      for (int unsigned b = 0; b < FSB; b++) begin
        vpc_t p;
        p        = bank_pc(VAW'({c, 4'b0}), b);
        cd[i][b] = (SET_W + 2 - FSW)'({c[7:2], p[5:4]} >> FSW);
      end
    end
  lv_f0mux #(
      .N(NT + 1),
      .W(SET_W)
  ) u_at (
      .own(arr_busy),
      .o  (inst_v ? fa_i[11:6] : pf_line[11:6]),
      .rdv,
      .ok (f2_ok),
      .go (f1_go),
      .fix(f2_fix),
      .d  (ct),
      .y  (aset)
  );
  for (genvar b = 0; b < FSB; b++) begin : g_ad
    logic [NT+3:0][SET_W+1-FSW:0] c;
    always_comb for (int i = 0; i < NT + 4; i++) c[i] = cd[i][b];
    lv_f0mux #(
        .N(NT + 1),
        .W(SET_W + 2 - FSW)
    ) u_a (
        .own(inst_v),
        .o  ((SET_W + 2 - FSW)'({fa_i[11:6], inst_c} >> FSW)),
        .rdv,
        .ok (f2_ok),
        .go (f1_go),
        .fix(f2_fix),
        .d  (c),
        .y  (dat_req.addr[b])
    );
  end

  assign tag_req.en    = (inst_v & inst_l) | pf_rd | rd_en;
  assign tag_req.we    = inst_v;
  assign tag_req.wmask = iway;
  assign tag_req.addr  = aset;
  assign tag_req.wdata = {W{fa_i[PAW-1:12]}};
  assign dat_req.we    = inst_v;
  logic [3:0][127:0] fd_i;
  assign fd_i          = fdata[inst_b];
  assign dat_req.wdata = fd_i[inst_c];
  always_comb
    for (int unsigned b = 0; b < FSB; b++)
      dat_req.en[b] = ({W{inst_v & ((FSB == 1) | (inst_c[0] == (b == 1)))}} & iway) | {W{rd_en}};  // never both: f0_fire waits for arr_busy

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      val  <= '0;
      vset <= '0;
    end else begin
      if (rd_en | pf_rd) vset <= aset;
      if (inval) val <= '0;
      else if (inst_v)
        for (int w = 0; w < W; w++) begin
          if (iway[w] & (inst_c == 2'd0))
            val[w][fa_i[11:6]] <= 1'b0;   // a read of the old line that is under way still gets it whole
          if (iway[w] & inst_l) val[w][fa_i[11:6]] <= 1'b1;
        end
    end
  // the next fetch address is known late: the valid bits are read in F1
  always_comb for (int w = 0; w < W; w++) val_q[w] = val[w][vset];

  // The outputs of the macros go straight into registers.  Tags of the prefetch have their own, because
  // the instruction in F2 still needs the others.
  always_ff @(posedge clk) begin
    if (f1_dcap) f2_dq <= dat_rd;
    if (f1_cap) tag_q <= tag_rd;
    if (pfs == PF_CAP) begin
      pf_tag <= tag_rd;
      pf_val <= val_q;
    end
  end
  // a fill buffer that gets a new address is compared with that
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) f2_fm <= '0;
    else
      for (int k = 0; k < NFB; k++) begin
        logic nw;
        nw = (alloc | pf_alloc) & (aidx == FBW'(k));
        if (f1_adv)
          f2_fm[k] <= (nw ? pf_line : fline[k]) == f1_pa;  // a demand miss does not advance
        else if (nw) f2_fm[k] <= alloc | (pf_line == f2_pa[PAW-1:6]);
      end
`ifndef SYNTHESIS
  always_ff @(posedge clk or negedge rst_n)
    if (rst_n && f2_lookup) begin
      for (int k = 0; k < NFB; k++)
      if (fmatch[k])
        a_fm :
        assert (f2_fm[k] == (fline[k] == f2_pa[PAW-1:6]))
        else $error("early compare with a fill buffer");
      a_al :
      assert (!(alloc && f1_adv))
      else $error("miss of an instruction that leaves F2");
    end
  always_ff @(posedge clk or negedge rst_n)
    if (rst_n && cxl)
      a_cx :
      assert (!alloc && !pf_alloc && fst[dem] == FB_REQ)
      else $error("withdrawn miss");
`endif
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) f2_val <= '0;
    else if (inval) f2_val <= '0;
    else if (f1_adv) f2_val <= val_q;

  // ------------------------------------------------------------------ F2 check
  logic [W-1:0] hw;
  logic [NFB-1:0] fm, fok;
  always_comb begin
    for (int w = 0; w < W; w++) hw[w] = f2_val[w] & (tag_q[w] == f2_pa[PAW-1:12]);
    for (int k = 0; k < NFB; k++) begin
      fm[k] = fmatch[k] & f2_fm[k];
      fok[k] = fm[k] & fbeat[k][f2_pa[5:4]] & ((FSB == 1) | (&f2_pa[5:4]) | fbeat[k][f2_pa[5:4] + 2'd1]);      // all blocks are there
    end
    f2_data = '0;
    for (int k = 0; k < FSB; k++) begin
      logic [1:0] n;
      n = f2_pa[5:4] + 2'(k);
      if (|fok) for (int b = 0; b < NFB; b++) f2_data[k] |= {128{fok[b]}} & fdata[b][n];
      else for (int w = 0; w < W; w++) f2_data[k] |= {128{hw[w]}} & f2_dq[(FSB==2)&n[0]][w];
    end
  end
  assign f2_hit = f2_lookup & ((|hw) | (|fok));
  assign f2_err = |(fok & ferr);

`ifndef SYNTHESIS
  ic_dat_rd_t ref_dq;  // the data as they are if they are taken with the tags
  always_ff @(posedge clk) if (f1_cap) ref_dq <= dat_rd;
  a_dq :
  assert property (@(posedge clk) disable iff (!rst_n) (f2_hit && (|hw) && !(|fok)) |-> f2_dq == ref_dq)
  else $error("data of F2 overwritten");
`endif

  // ------------------------------------------------------------- miss handling
  logic miss, afree;
  logic [NFB-1:0] ffree, ffull;
  always_comb begin
    for (int k = 0; k < NFB; k++) begin
      ffree[k] = (fst[k] == FB_IDLE) | (fst[k] == FB_DONE);
      ffull[k] = fst[k] == FB_FULL;
    end
    miss  = f2_lookup & ~f2_nc & ~(|hw) & ~(|fm) & ~f2_kill & ~inval;
    afree = |ffree;
    aidx  = lastinst;  // the first free one behind the line that was installed last
    for (int k = NFB - 1; k > 0; k--) if (ffree[lastinst+FBW'(k)]) aidx = lastinst + FBW'(k);
    alloc = miss & afree;
  end
  // PMP is too late for the start of a miss.  The buffer is taken in any case and given back in the next cycle.
  logic new_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) new_q <= 1'b0;
    else new_q <= alloc;
  assign cxl     = new_q & f2_deny;
  assign ev_miss = new_q & ~f2_deny;

  // next-line prefetch
  logic pf_hit;
  logic [FBW-1:0] pfn;  // lines to be fetched ahead behind pf_line
  logic [FBW-1:0] inst_n;  // next line to be installed
  always_comb begin
    inst_n = FBW'(NFB - 1);
    for (int k = NFB - 1; k >= 0; k--) if (ffull[k]) inst_n = FBW'(k);
  end
  assign pf_rd = (pfs == PF_READ) & ~inst_v;
  always_comb begin
    pf_hit = 1'b0;
    for (int w = 0; w < W; w++) if (pf_val[w] && pf_tag[w] == pf_line[PAW-1:12]) pf_hit = 1'b1;
    for (int k = 0; k < NFB; k++) if (fmatch[k] && fline[k] == pf_line) pf_hit = 1'b1;
    // not the buffer that F2 reads: its line may have been installed after the valid bits were read for F2
    pf_alloc = (pfs == PF_CHECK) & ~pf_hit & afree & ~miss & ~inval & ~(f2_lookup & fm[aidx]);
  end

  assign ev_pf    = pf_alloc;
  assign ev_nobuf = miss & ~afree;

  // Installation of complete lines, one beat per cycle.  Until then instructions come from the fill buffer, so
  // it waits for cycles in which no fetch wants the arrays or can use them, or until a miss needs the buffer.
  // tree PLRU in heap order: node 1 is the root, a set bit points to the upper half
  logic [SETS-1:0][W-1:0] plru;  // bit 0 is not used
  logic [   W-1:0]        pl;
  logic [WW-1:0] vic, vic_q;
  logic inst_a;  // way chosen
  logic f2_wait;  // F2 waits for data or for a buffer
  assign inst_v = inst_a & (f0_idle | f2_wait);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) f2_wait <= 1'b0;
    else f2_wait <= f2_lookup & ~f2_hit & ~f2_nc & ~f2_kill & ~r_valid;
  assign inst_l = &inst_c;
  assign iway   = W'(1) << vic_q;
  always_comb begin
    logic [WW:0] n;  // unsigned: a signed index of WW bits would leave the vector
    pl = plru[fa_i[11:6]];
    n  = 1;
    for (int l = 0; l < WW; l++) n = {n[WW-1:0], pl[n[WW-1:0]]};
    vic = n[WW-1:0];
    for (int w = W - 1; w >= 0; w--) if (!val[w][fa_i[11:6]]) vic = WW'(w);
  end

  // AR: demand line first
  logic [FBW-1:0] arsel;
  logic [NFB-1:0] areq;
  always_comb begin
    for (int k = 0; k < NFB; k++) areq[k] = (fst[k] == FB_REQ) & ~(cxl & (dem == FBW'(k)));
    arsel = dem;
    for (int k = NFB - 1; k >= 0; k--) if (areq[k] & ~areq[dem]) arsel = FBW'(k);
  end
  assign ar_valid = |areq;
  assign ar_id    = arsel;
  assign ar_addr  = {faddr[arsel], 4'b0};

  logic             uv;
  logic [   WW-1:0] uw;
  logic [SET_W-1:0] us;
  always_comb begin
    uv = f2_hit & (|hw);
    us = f2_pa[11:6];
    uw = '0;
    for (int w = 0; w < W; w++) if (hw[w]) uw = WW'(w);
    if (inst_v & inst_l) begin
      uv = 1'b1;
      us = fa_i[11:6];
      uw = vic_q;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int k = 0; k < NFB; k++) begin
        fst[k]   <= FB_IDLE;
        faddr[k] <= '0;
      end
      fmatch <= '0;
      ferr <= '0;
      fbeat <= '0;
      fptr <= '0;
      lastinst <= '0;
      dem <= '0;
      pfn <= '0;
      pfs <= PF_IDLE;
      pf_line <= '0;
      plru <= '0;
      inst_a <= 1'b0;
      inst_b <= '0;
      inst_c <= '0;
      vic_q <= '0;
    end else begin
      if (ar_valid && ar_ready) fst[arsel] <= FB_FILL;
      if (r_valid) begin
        fbeat[r_id][fptr[r_id]] <= 1'b1;
        fptr[r_id] <= fptr[r_id] + 1'b1;
        if (r_err) ferr[r_id] <= 1'b1;
        if (r_last) fst[r_id] <= (fmatch[r_id] && !r_err && !ferr[r_id]) ? FB_FULL : FB_DONE;
      end
      if (~inst_a) begin
        // the buffer is chosen first, the way of its set one cycle later
        if (fst[inst_b] == FB_FULL) inst_a <= 1'b1;
        else inst_b <= inst_n;
        inst_c <= '0;
        vic_q  <= vic;
      end else if (inst_v) begin
        inst_c <= inst_c + 1'b1;
        if (inst_l) begin
          inst_a <= 1'b0;
          fst[inst_b] <= FB_DONE;
          lastinst <= inst_b;
        end
      end
      // a line with a bus error is given up after the fault, so that the next try asks the bus again
      if (f2_kill)
        for (int k = 0; k < NFB; k++) if (fst[k] == FB_DONE && ferr[k]) fmatch[k] <= 1'b0;
      if (alloc | pf_alloc) begin
        fst[aidx]    <= FB_REQ;
        fmatch[aidx] <= 1'b1;
        ferr[aidx]   <= 1'b0;
        fbeat[aidx]  <= '0;
        faddr[aidx]  <= alloc ? f2_pa[PAW-1:4] : {pf_line, 2'b00};
        fptr[aidx]   <= alloc ? f2_pa[5:4] : 2'b00;
        if (alloc) dem <= aidx;
      end
      case (pfs)
        PF_IDLE: ;
        PF_READ: if (!inst_v) pfs <= PF_CAP;
        PF_CAP:  pfs <= PF_CHECK;
        // a complete line that is still to be installed gives its buffer free soon
        default:
        if (pf_hit | pf_alloc | ~(afree | (|ffull))) begin
          pfs <= PF_IDLE;
          // the line behind it, if there is one in this page
          if ((pf_hit | pf_alloc) && pfn != '0 && pf_line[11:6] != 6'h3f) begin
            pfs     <= PF_READ;
            pf_line <= pf_line + 1'b1;
            pfn     <= pfn - 1'b1;
          end
        end
      endcase
      if (alloc) begin
        pfs <= (f2_pa[11:6] != 6'h3f) ? PF_READ : PF_IDLE;
        pf_line <= f2_pa[PAW-1:6] + 1'b1;
        pfn <= FBW'(IC_PF - 1);
      end
      if (cxl) begin
        fst[dem] <= FB_IDLE;
        fmatch[dem] <= 1'b0;
        pfs <= PF_IDLE;
      end
      if (inval) begin
        fmatch <= '0;
        pfs <= PF_IDLE;
        inst_a <= 1'b0;
        for (int k = 0; k < NFB; k++) if (fst[k] == FB_FULL) fst[k] <= FB_DONE;
        if (r_valid && r_last) fst[r_id] <= FB_DONE;
      end
      if (uv) begin
        logic [WW:0] n;
        n = 1;
        for (int l = 0; l < WW; l++) begin
          plru[us][n[WW-1:0]] <= ~uw[WW-1-l];
          n = {n[WW-1:0], uw[WW-1-l]};
        end
      end
    end
  end
  always_ff @(posedge clk) if (r_valid) fdata[r_id][fptr[r_id]] <= r_data;
endmodule
