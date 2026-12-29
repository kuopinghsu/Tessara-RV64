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
// lv_rename : register renaming, DW instructions per cycle
//
// Gives every instruction the physical registers of its sources and a new one for its result, and
// notes the register that this one replaces: it is free again when the instruction commits.
// Sources that an older instruction of the same group writes get the new register of that
// instruction.
//
//   * separate integer and FP map tables, explicit physical register files
//   * free lists are circular FIFOs, so recovering from a misprediction only needs the read pointer
//     of the checkpoint
//   * one checkpoint per conditional branch / JALR, up to NSN per cycle, released in order; one that
//     is released can train the branch prediction (ck_rel), and the second one of a cycle does not
//   * a second pair of map tables follows the committed instructions; a flush of the whole pipeline
//     goes back to it
//
// A group may be taken in parts: fit marks the instructions that find a checkpoint, take those that
// really go, for which registers have to be free and the next stage ready.
// ============================================================================
module lv_rename
  import lv_pkg::*;
(
    input logic clk,
    input logic rst_n,
    // renaming
    input logic [DW-1:0] v,
    input dec_t [DW-1:0] d,
    input logic out_rdy,
    input logic [DW-1:0] blk,  // slot is cancelled (decode redirect of an older one)
    output logic [DW-1:0] take,
    output logic [DW-1:0] fit,  // take, if there is room behind (ok)
    output logic ok,  // late: out_rdy, and enough free registers
    output ren_t [DW-1:0] o,
    output logic nx_v,  // the next DW free registers of each file; they are not in use
    output logic [DW-1:0][PRW-1:0] nx_i,
    output logic [DW-1:0][PRW-1:0] nx_f,
    // branch resolution
    input logic [NBR-1:0] res_v,
    input logic [NBR-1:0][SNW-1:0] res_snap,
    input logic rec_v,  // restore checkpoint rec_snap
    input logic [SNW-1:0] rec_snap,
    input logic flush,  // restore committed state
    output logic ck_rel,  // the oldest checkpoint is given free: its branch and all older ones are resolved
    output logic [SNW-1:0] ck_ix,
    // commit
    input logic [DW-1:0] c_v,  // commits with a destination
    input logic [DW-1:0] c_fp,
    input logic [DW-1:0][4:0] c_rd,
    input logic [DW-1:0][PRW-1:0] c_pd,
    input logic [DW-1:0][PRW-1:0] c_pold
);
  // Free lists: FLx registers in a FIFO of FSx entries, a power of two
  localparam int unsigned FLI  = NPI - 32;
  localparam int unsigned FLIW = $clog2(FLI);
  localparam int unsigned FSI  = 1 << FLIW;
  localparam int unsigned FLF  = NPF - 32;
  localparam int unsigned FLFW = $clog2(FLF);
  localparam int unsigned FSF  = 1 << FLFW;
  localparam int unsigned CW   = $clog2(DW + 1);

  logic [31:0][PRW-1:0] imap, fmap, cimap, cfmap;
  logic [PRW-1:0] ifl[0:FSI-1];
  logic [PRW-1:0] ffl[0:FSF-1];
  logic [FLIW:0] ihd, ichd, itl;
  logic [FLFW:0] fhd, fchd, ftl;

  // checkpoints
  logic [31:0][PRW-1:0] simap[0:NSNAP-1];
  logic [31:0][PRW-1:0] sfmap[0:NSNAP-1];
  logic [FLIW:0] sihd[0:NSNAP-1];
  logic [FLFW:0] sfhd[0:NSNAP-1];
  logic [NSNAP-1:0] sdone, smis;  // its branch is resolved, was mispredicted
  logic [SNW:0] sh, st, sn;

  logic ifree, ffree;
  logic [NSN-1:0] snfree;  // room for one, two checkpoints
  assign ifree = (FLIW+1)'(itl - ihd) >= (FLIW+1)'(DW);
  assign ffree = (FLFW+1)'(ftl - fhd) >= (FLFW+1)'(DW);
  assign sn    = st - sh;
  always_comb for (int k = 0; k < NSN; k++) snfree[k] = sn <= (SNW + 1)'(NSNAP - 1 - k);
  assign ok = out_rdy & ifree & ffree;

  // what the older slots of the group need, taken or not: checkpoints and registers
  logic [DW-1:0][CW-1:0] ns, ni, nf;
  always_comb begin
    logic [CW-1:0] a, b, c;
    a = '0;
    b = '0;
    c = '0;
    for (int s = 0; s < DW; s++) begin
      logic vi, vf;
      ns[s] = a;
      ni[s] = b;
      nf[s] = c;
      vi = v[s] & d[s].rd_v & ~d[s].rd_fp;
      vf = v[s] & d[s].rd_v & d[s].rd_fp;
      if (v[s] & d[s].snap) a = a + 1'b1;
      if (vi) b = b + 1'b1;
      if (vf) c = c + 1'b1;
    end
  end
  always_comb begin
    logic all;
    all = 1'b1;
    for (int s = 0; s < DW; s++) begin
      logic sok;
      sok = ~d[s].snap;
      for (int k = 0; k < NSN; k++) sok |= (ns[s] == CW'(k)) & snfree[k];
      fit[s] = v[s] & ~blk[s] & all & sok;
      all    = all & (fit[s] | ~v[s]);
    end
    take = fit & {DW{ok}};  // out_rdy is late
  end

  // allocation
  logic [DW-1:0] wi, wf, ai, af, tsn;  // wi, wf: writes an integer or FP register
  always_comb
    for (int s = 0; s < DW; s++) begin
      wi[s]  = d[s].rd_v & ~d[s].rd_fp;
      wf[s]  = d[s].rd_v & d[s].rd_fp;
      ai[s]  = take[s] & wi[s];
      af[s]  = take[s] & wf[s];
      tsn[s] = take[s] & d[s].snap;
    end
  assign nx_v = ifree & ffree;  // nothing is taken otherwise
  always_comb
    for (int s = 0; s < DW; s++) begin
      nx_i[s] = ifl[FLIW'(ihd[FLIW-1:0]+FLIW'(s))];
      nx_f[s] = ffl[FLFW'(fhd[FLFW-1:0]+FLFW'(s))];
    end

  function automatic logic [PRW-1:0] look(input logic [31:0][PRW-1:0] im,
                                          input logic [31:0][PRW-1:0] fm, input logic fp,
                                          input logic [4:0] r);
    return fp ? fm[r] : im[r];
  endfunction

  logic [DW-1:0][PRW-1:0] pd;
  always_comb
    for (int s = 0; s < DW; s++) begin
      pd[s] = nx_i[0];
      if (d[s].rd_fp) pd[s] = nx_f[0];
      for (int k = 1; k <= s; k++) begin
        if (~d[s].rd_fp & (ni[s] == CW'(k))) pd[s] = nx_i[k];
        if (d[s].rd_fp & (nf[s] == CW'(k))) pd[s] = nx_f[k];
      end
    end
  always_comb
    for (int s = 0; s < DW; s++) begin
      o[s].d    = d[s];
      o[s].ps1  = look(imap, fmap, d[s].rs1_fp, d[s].rs1);
      o[s].ps2  = look(imap, fmap, d[s].rs2_fp, d[s].rs2);
      o[s].ps3  = fmap[d[s].rs3];
      o[s].pold = look(imap, fmap, d[s].rd_fp, d[s].rd);
      o[s].snap = st[SNW-1:0] + SNW'(ns[s]);
      o[s].pd   = pd[s];
      // dependencies inside the group: the youngest older slot counts
      for (int k = 0; k < s; k++)
      if (v[k] && d[k].rd_v) begin
        if (d[s].rs1 == d[k].rd && d[s].rs1_fp == d[k].rd_fp) o[s].ps1 = pd[k];
        if (d[s].rs2 == d[k].rd && d[s].rs2_fp == d[k].rd_fp) o[s].ps2 = pd[k];
        if (d[s].rs3 == d[k].rd && d[k].rd_fp) o[s].ps3 = pd[k];
        if (d[s].rd == d[k].rd && d[s].rd_fp == d[k].rd_fp) o[s].pold = pd[k];
      end
    end

  // next map
  logic [31:0][PRW-1:0] imap_n, fmap_n;
  logic [FLIW:0] ihd_n;
  logic [FLFW:0] fhd_n;
  logic [CW-1:0] nsn;
  always_comb begin
    imap_n = imap;
    fmap_n = fmap;
    ihd_n = ihd;
    fhd_n = fhd;
    nsn = '0;
    for (int s = 0; s < DW; s++) begin
      if (ai[s]) imap_n[d[s].rd] = pd[s];
      if (af[s]) fmap_n[d[s].rd] = pd[s];
      // take is late and only chooses: with slot s, all valid ones before it are taken
      if (take[s]) begin
        ihd_n = ihd + (FLIW + 1)'(ni[s]) + (FLIW + 1)'(wi[s]);
        fhd_n = fhd + (FLFW + 1)'(nf[s]) + (FLFW + 1)'(wf[s]);
        nsn   = ns[s] + CW'(d[s].snap);
      end
    end
  end

  // A checkpoint is written one cycle later from the registered maps (no branch resolves that
  // early).  The changes made by the slots behind the branch are taken back, the youngest first.
  logic [NSN-1:0] sq_v;
  logic [NSN-1:0][DW-1:0] sq_ui, sq_uf;  // slots to take back
  logic [NSN-1:0][SNW-1:0] sq_ix;
  logic [ DW-1:0][    4:0] sq_rd;
  logic [ DW-1:0][PRW-1:0] sq_old;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) sq_v <= '0;
    else
      for (int n = 0; n < NSN; n++)
        sq_v[n] <= (nsn > CW'(n)) & ~rec_v;  // what is taken in the cycle of rec_v does not count
  always_ff @(posedge clk) begin
    for (int s = 0; s < DW; s++) begin
      sq_rd[s]  <= d[s].rd;
      sq_old[s] <= o[s].pold;
    end
    for (int n = 0; n < NSN; n++) begin
      sq_ix[n] <= st[SNW-1:0] + SNW'(n);
      for (int s = 0; s < DW; s++) begin
        logic y;  // behind branch n of the group
        y = 1'b0;
        for (int k = 0; k < s; k++) y |= tsn[k] & (ns[k] == CW'(n));
        sq_ui[n][s] <= y & ai[s];
        sq_uf[n][s] <= y & af[s];
      end
      if (sq_v[n]) begin
        logic [31:0][PRW-1:0] mi, mf;
        logic [FLIW:0] hi;
        logic [FLFW:0] hf;
        mi = imap;
        mf = fmap;
        hi = ihd;
        hf = fhd;
        for (int s = DW - 1; s > 0; s--) begin
          if (sq_ui[n][s]) mi[sq_rd[s]] = sq_old[s];
          if (sq_uf[n][s]) mf[sq_rd[s]] = sq_old[s];
          hi = hi - (FLIW + 1)'(sq_ui[n][s]);
          hf = hf - (FLFW + 1)'(sq_uf[n][s]);
        end
        simap[sq_ix[n]] <= mi;
        sfmap[sq_ix[n]] <= mf;
        sihd[sq_ix[n]]  <= hi;
        sfhd[sq_ix[n]]  <= hf;
      end
    end
  end

  // commit side
  logic [DW-1:0] ci, cf;
  logic [DW:0][CW-1:0] cin, cfn;  // older commits of the cycle
  assign ci = c_v & ~c_fp;
  assign cf = c_v & c_fp;
  always_comb begin
    logic [CW-1:0] a, b;
    a = '0;
    b = '0;
    for (int s = 0; s < DW; s++) begin
      cin[s] = a;
      cfn[s] = b;
      a = a + CW'(ci[s]);
      b = b + CW'(cf[s]);
    end
    cin[DW] = a;
    cfn[DW] = b;
  end

  // Checkpoints given free, oldest first.  Only one in a cycle if its branch trains the direction tables then: their
  // records have the numbers of the checkpoints, so none is overwritten before.  When most of them are in use, a second one
  // goes with it and its branch trains nothing, or a loop with two branches in a group would have to wait for checkpoints.  Not
  // the one of a mispredicted branch, which has something to say to the tables.
  logic sfew;
  always_ff @(posedge clk) sfew <= sn >= (SNW + 1)'(NSNAP - NSNAP / 4);
  logic [NSN-1:0] rel;
  always_comb begin
    logic all;
    all = 1'b1;
    for (int n = 0; n < NSN; n++) begin
      rel[n] = all & (sn > (SNW + 1)'(n)) & sdone[SNW'(sh[SNW-1:0]+SNW'(n))] &
          (n == 0 || !TRN_ORD || (sfew & ~smis[SNW'(sh[SNW-1:0]+SNW'(n))]));
      all = rel[n];
    end
  end
  assign ck_rel = rel[0];
  assign ck_ix  = sh[SNW-1:0];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < 32; i++) begin
        imap[i]  <= PRW'(i);
        fmap[i]  <= PRW'(i);
        cimap[i] <= PRW'(i);
        cfmap[i] <= PRW'(i);
      end
      for (int i = 0; i < FSI; i++) ifl[i] <= (i < FLI) ? PRW'(32 + i) : '0;
      for (int i = 0; i < FSF; i++) ffl[i] <= (i < FLF) ? PRW'(32 + i) : '0;
      ihd <= '0;
      ichd <= '0;
      itl <= (FLIW + 1)'(FLI);
      fhd <= '0;
      fchd <= '0;
      ftl <= (FLFW + 1)'(FLF);
      sh <= '0;
      st <= '0;
      sdone <= '0;
      smis <= '0;
    end else begin
      // speculative state
      if (flush) begin
        imap <= cimap;
        fmap <= cfmap;
        ihd <= ichd;
        fhd <= fchd;
        sh <= '0;
        st <= '0;
        sdone <= '0;
      end else begin
        if (rec_v) begin
          imap <= simap[rec_snap];
          fmap <= sfmap[rec_snap];
          ihd <= sihd[rec_snap];
          fhd <= sfhd[rec_snap];
          st <= sh + {1'b0, SNW'(rec_snap - sh[SNW-1:0])} + 1'b1;
          smis[rec_snap] <= 1'b1;
        end else begin
          imap <= imap_n;
          fmap <= fmap_n;
          ihd  <= ihd_n;
          fhd  <= fhd_n;
          st   <= st + (SNW + 1)'(nsn);
          for (int n = 0; n < NSN; n++)
          if (nsn > CW'(n)) begin
            sdone[SNW'(st[SNW-1:0]+SNW'(n))] <= 1'b0;
            smis[SNW'(st[SNW-1:0]+SNW'(n))]  <= 1'b0;
          end
        end
        for (int b = 0; b < NBR; b++) if (res_v[b]) sdone[res_snap[b]] <= 1'b1;
        for (int n = 0; n < NSN; n++) if (rel[n]) sdone[SNW'(sh[SNW-1:0]+SNW'(n))] <= 1'b0;
        sh <= sh + (SNW + 1)'($countones(rel));
      end
      // committed state
      for (int s = 0; s < DW; s++) begin
        if (ci[s]) begin
          cimap[c_rd[s]] <= c_pd[s];
          ifl[FLIW'(itl[FLIW-1:0]+FLIW'(cin[s]))] <= c_pold[s];
        end
        if (cf[s]) begin
          cfmap[c_rd[s]] <= c_pd[s];
          ffl[FLFW'(ftl[FLFW-1:0]+FLFW'(cfn[s]))] <= c_pold[s];
        end
      end
      itl  <= itl + (FLIW + 1)'(cin[DW]);
      ftl  <= ftl + (FLFW + 1)'(cfn[DW]);
      ichd <= ichd + (FLIW + 1)'(cin[DW]);
      fchd <= fchd + (FLFW + 1)'(cfn[DW]);
    end
  end
endmodule
