// ============================================================================
// Issue queue: N entries, two enqueue ports, oldest first (age matrix).
// Port 0 issues the oldest instruction.  With NI = 2, port 1 issues the youngest one
// of class 1 (loads): the two selections do not wait for each other, and in loops
// that follow pointers the youngest load is the one the next iteration waits for.
// Loads wake their consumers before the hit is known; every
// source keeps a vector of the unconfirmed loads it depends on.  An issued
// entry stays in the queue until that vector is empty and is re-armed when
// the load reports a cancel.
// ============================================================================
module lv_iq import lv_pkg::*; #(
  parameter int unsigned N    = 12,
  parameter int unsigned NSRC = 2,
  parameter int unsigned PW   = 64,
  parameter bit          CB   = 1'b1,       // cls_block is used
  parameter bit          C1   = 1'b0,       // the only classes are 0 and 1, and only 1 is ever blocked
  parameter int unsigned NI   = 1           // issue ports
) (
  input  logic                           clk,
  input  logic                           rst_n,
  input  kill_t                          kill,
  // enqueue
  output logic                           free1,
  output logic                           free2,
  output logic [$clog2(N+1)-1:0]         occ,
  input  logic  [1:0]                    enq_v,
  input  logic  [1:0][PW-1:0]            enq_pl,
  input  rob_t  [1:0]                    enq_rob,
  input  logic  [1:0][2:0]               enq_cls,
  input  logic  [1:0]                    enq_head,
  input  ptag_t [1:0][NSRC-1:0]          enq_tag,
  input  logic  [1:0][NSRC-1:0]          enq_rdy,      // state in the next cycle
  input  logic  [1:0][NSRC-1:0][LDVW-1:0] enq_ldv,
  // wakeup
  input  wake_t [NWK-1:0]                wk,
  input  logic  [NLP-1:0]                cancel,
  // issue
  input  rob_t                           rob_head,
  input  logic                           stall,        // port 0
  input  logic  [7:0]                    cls_block,
  output logic  [NI-1:0]                 iss_v,
  output logic  [NI-1:0]                 iss_w,        // same, for wakeup: ignores kills
  output logic                           cls1_e,       // an entry of class 1 can issue (kills ignored)
  output logic  [NI-1:0][PW-1:0]         iss_pl,
  output rob_t  [NI-1:0]                 iss_rob,
  output ptag_t [NI-1:0][NSRC-1:0]       iss_tag,
  output logic  [NI-1:0][LDVW-1:0]       iss_ldv,
  // every entry and its grant (for wakeup), to match tags ahead of the selection
  output logic  [N-1:0]                  ent_g,
  output logic  [N-1:0][PW-1:0]          ent_pl,
  output logic  [N-1:0][LDVW-1:0]        ent_ldv
);
  logic  [N-1:0]                    val, isd, hw, hok;    // hok: oldest, or need not be
  logic  [N-1:0][PW-1:0]            pl;
  rob_t  [N-1:0]                    rob;
  logic  [N-1:0][2:0]               cls;
  ptag_t [N-1:0][NSRC-1:0]          tag;
  logic  [N-1:0][NSRC-1:0]          rdy;
  logic  [N-1:0][NSRC-1:0][LDVW-1:0] ldv;
  logic  [N-1:0][N-1:0]             older;       // older[i][j]: j is older than i

  // ---------------------------------------------------------------- selection
  // Kill and cancel are checked for every entry in parallel with the selection:
  // both arrive late and must not wait for the payload multiplexer.
  logic [N-1:0] elig, el1, gnt, vcn, kld;
  logic [NI-1:0][N-1:0] gp;
  logic same;
  always_comb begin
    for (int i = 0; i < N; i++)
      elig[i] = val[i] & ~isd[i] & (&rdy[i]) & ~(C1 ? cls[i][0] & cls_block[1] : CB & cls_block[cls[i]]) & hok[i];
    for (int i = 0; i < N; i++) gp[0][i] = elig[i] & ~(|(elig & older[i])) & ~stall;
    for (int i = 0; i < N; i++) el1[i] = elig[i] & (cls[i] == 3'd1);
    cls1_e = |el1;
    if (NI > 1)
      for (int i = 0; i < N; i++) begin
        gp[NI-1][i] = el1[i];                   // the youngest: no entry of class 1 has this one as an older one
        for (int j = 0; j < N; j++) gp[NI-1][i] &= ~(el1[j] & older[j][i]);
      end
    gnt = '0;
    for (int q = 0; q < NI; q++) gnt |= gp[q];
    same = (NI > 1) & (|(gp[0] & gp[NI-1]));    // port 0 has it already
    for (int i = 0; i < N; i++) begin
      kld[i] = is_killed(kill, rob[i]);
      vcn[i] = 1'b0;                            // a source is being cancelled
      for (int s = 0; s < NSRC; s++) vcn[i] |= ldv_hit(ldv[i][s], cancel);
    end
  end
  localparam int unsigned MW = PW + $bits(rob_t) + NSRC*TGW + LDVW;
  logic [N-1:0][MW-1:0] mx;
  always_comb for (int i = 0; i < N; i++) mx[i] = {pl[i], rob[i], tag[i], ent_ldv[i]};
  for (genvar q = 0; q < NI; q++) begin : g_mx
    lv_aomux #(.N(N), .W(MW)) u_m (.sel(gp[q]), .d(mx), .y({iss_pl[q], iss_rob[q], iss_tag[q], iss_ldv[q]}));
  end
  // A cancel seen in the cycle of selection voids the grant.  The consumers of a
  // killed operation are younger and die with it, so their wakeup is harmless.
  assign ent_g = gnt & ~vcn;
  assign ent_pl = pl;
  always_comb
    for (int i = 0; i < N; i++) begin
      ent_ldv[i] = '0;
      for (int s = 0; s < NSRC; s++) ent_ldv[i] |= ldv[i][s];
    end
  always_comb
    for (int q = 0; q < NI; q++) begin
      iss_w[q] = (|(gp[q] & ~vcn))        & ~((q != 0) & same);
      iss_v[q] = (|(gp[q] & ~vcn & ~kld)) & ~((q != 0) & same);
    end

  // -------------------------------------------------------------- free entries
  localparam int unsigned CW = $clog2(N+1);
  logic [$clog2(N)-1:0] f0, f1;
  logic [CW-1:0]        pc;
  always_comb begin
    f0 = '0; f1 = '0; pc = '0;
    for (int i = N-1; i >= 0; i--) if (!val[i]) f0 = ($clog2(N))'(i);
    for (int i = N-1; i >= 0; i--) if (!val[i] && ($clog2(N))'(i) != f0) f1 = ($clog2(N))'(i);
    for (int i = 0; i < N; i++) pc = pc + CW'(val[i]);
  end
  // Occupancy is registered: enqueues count at once, freed entries one cycle
  // later.  The enqueue strobes arrive late and only select a result.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin occ <= '0; free1 <= 1'b1; free2 <= 1'b1; end
    else
      case (enq_v)
        2'b00:   begin occ <= pc;           free1 <= pc <= CW'(N-1); free2 <= pc <= CW'(N-2); end
        2'b11:   begin occ <= pc + CW'(2);  free1 <= pc <= CW'(N-3); free2 <= pc <= CW'(N-4); end
        default: begin occ <= pc + CW'(1);  free1 <= pc <= CW'(N-2); free2 <= pc <= CW'(N-3); end
      endcase

  // ------------------------------------------------------------- source update
  logic [N-1:0][NSRC-1:0]           rdy_n;
  logic [N-1:0][NSRC-1:0][LDVW-1:0] ldv_n;
  logic [N-1:0]                     hitc, spec;
  always_comb
    for (int i = 0; i < N; i++) begin
      logic            wh;
      logic [LDVW-1:0] wl;
      hitc[i] = 1'b0; spec[i] = 1'b0;
      for (int s = 0; s < NSRC; s++) begin
        rdy_n[i][s] = rdy[i][s];
        ldv_n[i][s] = ldv_age(ldv[i][s]);
        if (ldv_hit(ldv[i][s], cancel)) begin
          rdy_n[i][s] = 1'b0; ldv_n[i][s] = '0; hitc[i] = 1'b1;
        end
        // an entry that has been selected gets no further wakeups
        spec[i] = spec[i] | (|ldv_n[i][s]);
        // a tag has one producer, so at most one wakeup matches
        wh = 1'b0; wl = '0;
        for (int k = 0; k < NWK; k++)
          if (wk[k].v && wk[k].tag == tag[i][s]) begin wh = 1'b1; wl |= wk[k].ldv; end
        if (wh) begin rdy_n[i][s] = 1'b1; ldv_n[i][s] = wl; end
      end
    end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      val <= '0; isd <= '0; hw <= '0; hok <= '0; rdy <= '0; ldv <= '0; older <= '0;
    end else begin
      rdy <= rdy_n; ldv <= ldv_n;
      // an instruction that is the oldest stays so until it completes
      for (int i = 0; i < N; i++) hok[i] <= ~hw[i] | (rob[i] == rob_head);
      for (int i = 0; i < N; i++) begin
        if (gnt[i] & ~vcn[i]) begin
          if (spec[i]) isd[i] <= 1'b1; else val[i] <= 1'b0;
        end else if (isd[i]) begin
          if (hitc[i])       isd[i] <= 1'b0;
          else if (!spec[i]) begin val[i] <= 1'b0; isd[i] <= 1'b0; end
        end
        if (kld[i]) begin val[i] <= 1'b0; isd[i] <= 1'b0; end
      end
      for (int e = 0; e < 2; e++)
        if (enq_v[e]) begin
          logic [$clog2(N)-1:0] ix;
          ix = (e == 1 && enq_v[0]) ? f1 : f0;
          val[ix] <= 1'b1; isd[ix] <= 1'b0; hw[ix] <= enq_head[e]; hok[ix] <= ~enq_head[e];
          rdy[ix] <= enq_rdy[e]; ldv[ix] <= enq_ldv[e];
          older[ix] <= val;
          for (int i = 0; i < N; i++) if (i != int'(ix)) older[i][ix] <= 1'b0;
          if (e == 1 && enq_v[0]) older[ix][f0] <= 1'b1;
        end
    end
  end
  always_ff @(posedge clk)
    for (int e = 0; e < 2; e++)
      if (enq_v[e]) begin
        logic [$clog2(N)-1:0] ix;
        ix = (e == 1 && enq_v[0]) ? f1 : f0;
        pl[ix] <= enq_pl[e]; rob[ix] <= enq_rob[e]; cls[ix] <= enq_cls[e]; tag[ix] <= enq_tag[e];
      end
endmodule
