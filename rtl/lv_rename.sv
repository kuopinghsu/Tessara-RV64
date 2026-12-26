// ============================================================================
// Register renaming, two instructions per cycle
//   * separate integer and FP map tables, explicit physical register files
//   * free lists are circular FIFOs, so recovering from a misprediction only
//     needs the read pointer of the checkpoint
//   * one checkpoint per conditional branch / JALR, released in order
// ============================================================================
module lv_rename
  import lv_pkg::*;
(
    input  logic                    clk,
    input  logic                    rst_n,
    // renaming
    input  logic [    1:0]          v,
    input  dec_t [    1:0]          d,
    input  logic                    out_rdy,
    input  logic                    s1_block,  // slot 1 is cancelled (decode redirect)
    output logic [    1:0]          take,
    output ren_t [    1:0]          o,
    // branch resolution
    input  logic                    res_v,
    input  logic [SNW-1:0]          res_snap,
    input  logic                    rec_v,     // restore checkpoint rec_snap
    input  logic [SNW-1:0]          rec_snap,
    input  logic                    flush,     // restore committed state
    // commit
    input  logic [    1:0]          c_v,       // commits with a destination
    input  logic [    1:0]          c_fp,
    input  logic [    1:0][    4:0] c_rd,
    input  logic [    1:0][PRW-1:0] c_pd,
    input  logic [    1:0][PRW-1:0] c_pold
);
  localparam int unsigned FLI = NPI - 32;
  localparam int unsigned FLIW = $clog2(FLI);
  localparam int unsigned FLF = NPF - 32;
  localparam int unsigned FLFW = $clog2(FLF);

  logic [31:0][PRW-1:0] imap, fmap, cimap, cfmap;
  logic [PRW-1:0] ifl[0:FLI-1];
  logic [PRW-1:0] ffl[0:FLF-1];
  logic [FLIW:0] ihd, ichd, itl;
  logic [FLFW:0] fhd, fchd, ftl;

  // checkpoints
  logic [31:0][PRW-1:0] simap[0:NSNAP-1];
  logic [31:0][PRW-1:0] sfmap[0:NSNAP-1];
  logic [FLIW:0] sihd[0:NSNAP-1];
  logic [FLFW:0] sfhd[0:NSNAP-1];
  logic [NSNAP-1:0] sdone;
  logic [SNW:0] sh, st;

  logic ifree2, ffree2, snfree;
  assign ifree2 = (FLIW + 1)'(itl - ihd) >= (FLIW + 1)'(2);
  assign ffree2 = (FLFW + 1)'(ftl - fhd) >= (FLFW + 1)'(2);
  assign snfree = (SNW + 1)'(st - sh) != (SNW + 1)'(NSNAP);

  logic ok;
  assign ok = out_rdy & ifree2 & ffree2;
  assign take[0] = v[0] & ok & (snfree | ~d[0].snap);
  assign take[1] = v[1] & ok & (take[0] | ~v[0]) & ~s1_block
                 & (~d[1].snap | (snfree & ~(v[0] & d[0].snap)));

  // allocation
  logic [1:0] ai, af;
  logic [PRW-1:0] ip0, ip1, fp0, fp1;
  always_comb begin
    for (int s = 0; s < 2; s++) begin
      ai[s] = take[s] & d[s].rd_v & ~d[s].rd_fp;
      af[s] = take[s] & d[s].rd_v & d[s].rd_fp;
    end
  end
  logic w0i, w0f;  // slot 0 writes (independent of take, for the bypass)
  assign w0i = v[0] & d[0].rd_v & ~d[0].rd_fp;
  assign w0f = v[0] & d[0].rd_v & d[0].rd_fp;
  assign ip0 = ifl[ihd[FLIW-1:0]];
  assign ip1 = w0i ? ifl[FLIW'(ihd[FLIW-1:0]+1'b1)] : ip0;
  assign fp0 = ffl[fhd[FLFW-1:0]];
  assign fp1 = w0f ? ffl[FLFW'(fhd[FLFW-1:0]+1'b1)] : fp0;

  function automatic logic [PRW-1:0] look(input logic [31:0][PRW-1:0] im,
                                          input logic [31:0][PRW-1:0] fm, input logic fp,
                                          input logic [4:0] r);
    return fp ? fm[r] : im[r];
  endfunction

  always_comb begin
    for (int s = 0; s < 2; s++) begin
      o[s].d    = d[s];
      o[s].ps1  = look(imap, fmap, d[s].rs1_fp, d[s].rs1);
      o[s].ps2  = look(imap, fmap, d[s].rs2_fp, d[s].rs2);
      o[s].ps3  = fmap[d[s].rs3];
      o[s].pold = look(imap, fmap, d[s].rd_fp, d[s].rd);
      o[s].snap = st[SNW-1:0];
    end
    o[0].pd = d[0].rd_fp ? fp0 : ip0;
    o[1].pd = d[1].rd_fp ? fp1 : ip1;
    // slot 0 -> slot 1 dependencies
    if (v[0] && d[0].rd_v) begin
      if (d[1].rs1 == d[0].rd && d[1].rs1_fp == d[0].rd_fp) o[1].ps1 = o[0].pd;
      if (d[1].rs2 == d[0].rd && d[1].rs2_fp == d[0].rd_fp) o[1].ps2 = o[0].pd;
      if (d[1].rs3 == d[0].rd && d[0].rd_fp) o[1].ps3 = o[0].pd;
      if (d[1].rd == d[0].rd && d[1].rd_fp == d[0].rd_fp) o[1].pold = o[0].pd;
    end
  end

  // next map
  logic [31:0][PRW-1:0] imap0, fmap0, imap1, fmap1;
  always_comb begin
    imap0 = imap;
    fmap0 = fmap;
    if (ai[0]) imap0[d[0].rd] = o[0].pd;
    if (af[0]) fmap0[d[0].rd] = o[0].pd;
    imap1 = imap0;
    fmap1 = fmap0;
    if (ai[1]) imap1[d[1].rd] = o[1].pd;
    if (af[1]) fmap1[d[1].rd] = o[1].pd;
  end
  logic [FLIW:0] ihd0, ihd1;
  logic [FLFW:0] fhd0, fhd1;
  assign ihd0 = ihd + (FLIW + 1)'(ai[0]);
  assign ihd1 = ihd0 + (FLIW + 1)'(ai[1]);
  assign fhd0 = fhd + (FLFW + 1)'(af[0]);
  assign fhd1 = fhd0 + (FLFW + 1)'(af[1]);

  logic sn0, sn1;
  assign sn0 = take[0] & d[0].snap;
  assign sn1 = take[1] & d[1].snap;

  // A checkpoint is written one cycle later from the registered maps (no branch resolves that
  // early).  If it belongs to slot 0, the change made by slot 1 is taken back.
  logic sq_v, sq_ui, sq_uf;
  logic [SNW-1:0] sq_ix;
  logic [    4:0] sq_rd;
  logic [PRW-1:0] sq_old;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) sq_v <= 1'b0;
    else sq_v <= sn0 | sn1;
  always_ff @(posedge clk) begin
    sq_ix  <= st[SNW-1:0];
    sq_ui  <= sn0 & ai[1];
    sq_uf  <= sn0 & af[1];
    sq_rd  <= d[1].rd;
    sq_old <= o[1].pold;
    if (sq_v) begin
      simap[sq_ix] <= imap;
      sfmap[sq_ix] <= fmap;
      if (sq_ui) simap[sq_ix][sq_rd] <= sq_old;
      if (sq_uf) sfmap[sq_ix][sq_rd] <= sq_old;
      sihd[sq_ix] <= ihd - (FLIW + 1)'(sq_ui);
      sfhd[sq_ix] <= fhd - (FLFW + 1)'(sq_uf);
    end
  end

  // commit side
  logic [1:0] ci, cf;
  assign ci = c_v & ~c_fp;
  assign cf = c_v & c_fp;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < 32; i++) begin
        imap[i]  <= PRW'(i);
        fmap[i]  <= PRW'(i);
        cimap[i] <= PRW'(i);
        cfmap[i] <= PRW'(i);
      end
      for (int i = 0; i < FLI; i++) ifl[i] <= PRW'(32 + i);
      for (int i = 0; i < FLF; i++) ffl[i] <= PRW'(32 + i);
      ihd <= '0;
      ichd <= '0;
      itl <= (FLIW + 1)'(FLI);
      fhd <= '0;
      fchd <= '0;
      ftl <= (FLFW + 1)'(FLF);
      sh <= '0;
      st <= '0;
      sdone <= '0;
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
          ihd  <= sihd[rec_snap];
          fhd  <= sfhd[rec_snap];
          st   <= sh + {1'b0, SNW'(rec_snap - sh[SNW-1:0])} + 1'b1;
        end else begin
          imap <= imap1;
          fmap <= fmap1;
          ihd  <= ihd1;
          fhd  <= fhd1;
          if (sn0 | sn1) begin
            st <= st + 1'b1;
            sdone[st[SNW-1:0]] <= 1'b0;
          end
        end
        if (res_v) sdone[res_snap] <= 1'b1;
        if (sh != st && sdone[sh[SNW-1:0]]) begin
          sh <= sh + 1'b1;
          sdone[sh[SNW-1:0]] <= 1'b0;
        end
      end
      // committed state
      for (int s = 0; s < 2; s++) begin
        if (ci[s]) cimap[c_rd[s]] <= c_pd[s];
        if (cf[s]) cfmap[c_rd[s]] <= c_pd[s];
      end
      if (ci[0]) ifl[itl[FLIW-1:0]] <= c_pold[0];
      if (ci[1]) ifl[FLIW'(itl[FLIW-1:0]+FLIW'(ci[0]))] <= c_pold[1];
      if (cf[0]) ffl[ftl[FLFW-1:0]] <= c_pold[0];
      if (cf[1]) ffl[FLFW'(ftl[FLFW-1:0]+FLFW'(cf[0]))] <= c_pold[1];
      itl  <= itl + (FLIW + 1)'(ci[0]) + (FLIW + 1)'(ci[1]);
      ftl  <= ftl + (FLFW + 1)'(cf[0]) + (FLFW + 1)'(cf[1]);
      ichd <= ichd + (FLIW + 1)'(ci[0]) + (FLIW + 1)'(ci[1]);
      fchd <= fchd + (FLFW + 1)'(cf[0]) + (FLFW + 1)'(cf[1]);
    end
  end
endmodule
