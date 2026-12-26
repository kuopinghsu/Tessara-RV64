// ============================================================================
// Issue queue: N entries, takes up to NE of the DW instructions of a cycle, oldest first (age matrix).
// Port 0 issues the oldest instruction.  With NI = 2, port 1 issues the youngest one
// of class 1 (loads): the two selections do not wait for each other, and in loops
// that follow pointers the youngest load is the one the next iteration waits for.
// Loads wake their consumers before the hit is known; every
// source keeps a vector of the unconfirmed loads it depends on.  An issued
// entry stays in the queue until that vector is empty and is re-armed when
// the load reports a cancel.
// IO: in-order issue.  The queue offers its oldest entry (with NI = 2 also the next one, if it is a load) and the core
// decides, because the order goes across all queues.  An instruction that was issued after a consumer of an unconfirmed
// load depends on that load as well (io_lx): if the load has no hit, both go back and start again in order.
// ============================================================================
module lv_iq
  import lv_pkg::*;
#(
    parameter int unsigned N    = 12,
    parameter int unsigned NSRC = 2,
    parameter int unsigned PW   = 64,
    parameter bit          CB   = 1'b1,  // cls_block is used
    parameter bit          C1   = 1'b0,  // the only classes are 0 and 1, and only 1 is ever blocked
    parameter int unsigned NI   = 1,     // issue ports
    parameter int unsigned NE   = 1,     // instructions taken per cycle, at most DW
    parameter bit          IO   = ~OOO   // in-order issue
) (
    input logic clk,
    input logic rst_n,
    input kill_t kill,
    // enqueue
    output logic [DW-1:0] free,  // room for one, two ...
    output logic [$clog2(N+1)-1:0] occ,
    input logic [DW-1:0] enq_v,  // at most NE of them
    input logic [DW-1:0][PW-1:0] enq_pl,
    input rob_t [DW-1:0] enq_rob,
    input logic [DW-1:0][2:0] enq_cls,
    input logic [DW-1:0] enq_head,
    input ptag_t [DW-1:0][NSRC-1:0] enq_tag,
    input logic [DW-1:0][NSRC-1:0] enq_rdy,  // state in the next cycle
    input logic [DW-1:0][NSRC-1:0][LDVW-1:0] enq_ldv,
    // wakeup
    input wake_t [NWK-1:0] wk,
    input logic [NLP-1:0] cancel,
    // issue
    input rob_t rob_head,
    input logic head_wait,  // the oldest instruction must not start yet (enq_head)
    input logic stall,  // port 0
    input logic [7:0] cls_block,
    output logic [NI-1:0] iss_v,
    output logic [NI-1:0] iss_w,  // same, for wakeup: ignores kills
    output logic cls1_e,  // an entry of class 1 can issue (kills ignored)
    output logic [NI-1:0][PW-1:0] iss_pl,
    output rob_t [NI-1:0] iss_rob,
    output ptag_t [NI-1:0][NSRC-1:0] iss_tag,
    output logic [NI-1:0][LDVW-1:0] iss_ldv,
    // every entry and its grant (for wakeup), to match tags ahead of the selection
    output logic [N-1:0] ent_g,
    output logic [N-1:0][PW-1:0] ent_pl,
    output logic [N-1:0][LDVW-1:0] ent_ldv,
    // in-order issue: what could go, how far it is behind the oldest instruction, and its loads; the oldest entry that cannot go
    output logic [NI-1:0] io_c,
    output rob_t [NI-1:0] io_d,
    output logic [NI-1:0][LDVW-1:0] io_l,
    output logic io_bv,
    output rob_t io_bd,
    input logic [NI-1:0] io_go,  // it goes
    input logic [NI-1:0][LDVW-1:0] io_lx  // loads it has to wait for in addition
);
  logic [N-1:0] val, isd, hw, hok;  // hok: oldest, or need not be
  logic  [N-1:0][  PW-1:0]           pl;
  rob_t  [N-1:0]                     rob;
  logic  [N-1:0][     2:0]           cls;
  ptag_t [N-1:0][NSRC-1:0]           tag;
  logic  [N-1:0][NSRC-1:0]           rdy;
  logic  [N-1:0][NSRC-1:0][LDVW-1:0] ldv;
  logic  [N-1:0][   N-1:0]           older;  // older[i][j]: j is older than i

  // ---------------------------------------------------------------- selection
  // Kill and cancel are checked for every entry in parallel with the selection:
  // both arrive late and must not wait for the payload multiplexer.
  logic [N-1:0] elig, el1, gnt, vcn, kld;
  logic [NI-1:0][N-1:0] gp;
  logic                 same;
  logic [NI-1:0][N-1:0] cd;  // in-order issue: the candidates
  always_comb begin
    for (int i = 0; i < N; i++) begin
      kld[i] = is_killed(kill, rob[i]);
      vcn[i] = 1'b0;  // a source is being cancelled
      for (int s = 0; s < NSRC; s++) vcn[i] |= ldv_hit(ldv[i][s], cancel);
    end
    for (int i = 0; i < N; i++)
    elig[i] = val[i] & ~isd[i] & (&rdy[i]) & ~(C1 ? cls[i][0] & cls_block[1] : CB & cls_block[cls[i]]) & hok[i];
    for (int i = 0; i < N; i++) gp[0][i] = elig[i] & ~(|(elig & older[i])) & ~stall;
    for (int i = 0; i < N; i++) el1[i] = elig[i] & (cls[i] == 3'd1);
    cls1_e = |el1;
    if (NI > 1)
      for (int i = 0; i < N; i++) begin
        gp[NI-1][i] = el1[i];  // the youngest: no entry of class 1 has this one as an older one
        for (int j = 0; j < N; j++) gp[NI-1][i] &= ~(el1[j] & older[j][i]);
      end
    if (IO) begin
      for (int q = 0; q < NI; q++) gp[q] = cd[q] & {N{io_go[q]}};
      cls1_e = 1'b0;
      for (int q = 0; q < NI; q++) cls1_e |= |(gp[q] & el1);
    end
    gnt = '0;
    for (int q = 0; q < NI; q++) gnt |= gp[q];
    same = (NI > 1) & (|(gp[0] & gp[NI-1]));  // port 0 has it already
  end
  if (IO) begin : g_io
    logic [N-1:0] un, f0, f1, bl, bo;
    always_comb begin
      un = val & ~isd;
      for (int i = 0; i < N; i++) f0[i] = un[i] & ~(|(un & older[i]));  // the oldest one
      for (int i = 0; i < N; i++)
      f1[i] = un[i] & ~f0[i] & ~(|(un & ~f0 & older[i]));  // the one behind it
      cd = '0;
      cd[0] = f0 & elig & ~vcn & {N{~stall}};
      if (NI > 1)
        for (int i = 0; i < N; i++) cd[NI-1][i] = f1[i] & elig[i] & ~vcn[i] & (cls[i] == 3'd1);
      bl = un & ~cd[0] & ~cd[NI-1];
      for (int i = 0; i < N; i++) bo[i] = bl[i] & ~(|(bl & older[i]));
      io_bv = |bl;
      io_bd = '0;
      io_d  = '0;
      io_l  = '0;
      for (int i = 0; i < N; i++) begin
        rob_t x;
        x = rob[i] - rob_head;
        io_bd |= x & {$bits(rob_t) {bo[i]}};
        for (int q = 0; q < NI; q++) begin
          io_d[q] |= x & {$bits(rob_t) {cd[q][i]}};
          for (int s = 0; s < NSRC; s++) io_l[q] |= ldv[i][s] & {LDVW{cd[q][i]}};
        end
      end
      for (int q = 0; q < NI; q++) io_c[q] = |cd[q];
    end
  end else begin : g_ooo
    assign cd = '0;
    assign io_c = '0;
    assign io_d = '0;
    assign io_l = '0;
    assign io_bv = 1'b0;
    assign io_bd = '0;
  end
  localparam int unsigned MW = PW + $bits(rob_t) + NSRC * TGW + LDVW;
  logic [N-1:0][MW-1:0] mx;
  always_comb for (int i = 0; i < N; i++) mx[i] = {pl[i], rob[i], tag[i], ent_ldv[i]};
  for (genvar q = 0; q < NI; q++) begin : g_mx
    lv_aomux #(
        .N(N),
        .W(MW)
    ) u_m (
        .sel(gp[q]),
        .d  (mx),
        .y  ({iss_pl[q], iss_rob[q], iss_tag[q], iss_ldv[q]})
    );
  end
  // A cancel seen in the cycle of selection voids the grant.  The consumers of a
  // killed operation are younger and die with it, so their wakeup is harmless.
  assign ent_g  = gnt & ~vcn;
  assign ent_pl = pl;
  always_comb
    for (int i = 0; i < N; i++) begin
      ent_ldv[i] = '0;
      for (int s = 0; s < NSRC; s++) ent_ldv[i] |= ldv[i][s];
      if (IO) for (int q = 0; q < NI; q++) ent_ldv[i] |= io_lx[q] & {LDVW{cd[q][i]}};
    end
  always_comb
    for (int q = 0; q < NI; q++) begin
      iss_w[q] = (|(gp[q] & ~vcn)) & ~((q != 0) & same);
      iss_v[q] = (|(gp[q] & ~vcn & ~kld)) & ~((q != 0) & same);
    end

  // -------------------------------------------------------------- free entries
  localparam int unsigned CW = $clog2(N + 1);
  localparam int unsigned IW = $clog2(N);
  logic [NE-1:0][IW-1:0] fe;  // the first NE free entries
  logic [DW-1:0][IW-1:0] ix;  // entry of each slot
  logic [CW-1:0]         pc;
  logic [  NE:0]         ne;  // instructions of this cycle, one-hot
  always_comb begin
    logic [N-1:0] u;
    u  = val;
    fe = '0;
    pc = '0;
    for (int e = 0; e < NE; e++) begin
      for (int i = N - 1; i >= 0; i--) if (!u[i]) fe[e] = IW'(i);
      u[fe[e]] = 1'b1;
    end
    for (int i = 0; i < N; i++) pc = pc + CW'(val[i]);
    for (int s = 0; s < DW; s++) begin
      logic [$clog2(DW+1)-1:0] n;
      n = '0;
      for (int k = 0; k < s; k++) n = n + ($clog2(DW + 1))'(enq_v[k]);
      ix[s] = fe[0];
      for (int e = 1; e < NE; e++) if (32'(n) == e) ix[s] = fe[e];
    end
    for (int k = 0; k <= NE; k++) ne[k] = $countones(enq_v) == k;
  end
  // Occupancy is registered: enqueues count at once, freed entries one cycle
  // later.  The enqueue strobes arrive late and only select a result.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      occ  <= '0;
      free <= DW'((1 << NE) - 1);
    end else begin
      logic [CW-1:0] o;
      o = '0;
      free <= '0;
      for (int k = 0; k <= NE; k++) o |= {CW{ne[k]}} & (pc + CW'(k));
      occ <= o;
      for (int f = 0; f < NE; f++) begin
        logic x;
        x = 1'b0;
        for (int k = 0; k <= NE; k++) x |= ne[k] & (pc <= CW'(N - 1 - f - k));
        free[f] <= x;
      end
    end
`ifndef SYNTHESIS
  a_ne :
  assert property (@(posedge clk) disable iff (!rst_n) $countones(enq_v) <= NE)
  else $error("too many instructions for an issue queue");
`endif

  // ------------------------------------------------------------- source update
  logic [N-1:0][NSRC-1:0]           rdy_n;
  logic [N-1:0][NSRC-1:0][LDVW-1:0] ldv_n;
  logic [N-1:0] hitc, spec;
  logic [N-1:0][LDVW-1:0] lx, lx_n;  // in-order issue: loads of older instructions, see io_lx
  always_comb
    for (int i = 0; i < N; i++) begin
      lx_n[i] = '0;
      if (IO) begin
        lx_n[i] = ldv_age(lx[i]);
        for (int q = 0; q < NI; q++) if (gp[q][i]) lx_n[i] = ldv_age(io_lx[q]);
      end
    end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) lx <= '0;
    else lx <= lx_n;
  always_comb
    for (int i = 0; i < N; i++) begin
      logic            wh;
      logic [LDVW-1:0] wl;
      hitc[i] = IO & isd[i] & ldv_hit(lx[i], cancel);
      spec[i] = IO & (|lx_n[i]);
      for (int s = 0; s < NSRC; s++) begin
        rdy_n[i][s] = rdy[i][s];
        ldv_n[i][s] = ldv_age(ldv[i][s]);
        if (ldv_hit(ldv[i][s], cancel)) begin
          rdy_n[i][s] = 1'b0;
          ldv_n[i][s] = '0;
          hitc[i] = 1'b1;
        end
        // an entry that has been selected gets no further wakeups
        spec[i] = spec[i] | (|ldv_n[i][s]);
        // a tag has one producer, so at most one wakeup matches
        wh = 1'b0;
        wl = '0;
        for (int k = 0; k < NWK; k++)
        if (wk[k].v && wk[k].tag == tag[i][s]) begin
          wh = 1'b1;
          wl |= wk[k].ldv;
        end
        if (wh) begin
          rdy_n[i][s] = 1'b1;
          ldv_n[i][s] = wl;
        end
      end
    end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      val <= '0;
      isd <= '0;
      hw <= '0;
      hok <= '0;
      rdy <= '0;
      ldv <= '0;
      older <= '0;
    end else begin
      rdy <= rdy_n;
      ldv <= ldv_n;
      // an instruction that is the oldest stays so until it completes
      for (int i = 0; i < N; i++) hok[i] <= ~hw[i] | ((rob[i] == rob_head) & ~head_wait);
      for (int i = 0; i < N; i++) begin
        if (gnt[i] & ~vcn[i]) begin
          if (spec[i]) isd[i] <= 1'b1;
          else val[i] <= 1'b0;
        end else if (isd[i]) begin
          if (hitc[i]) isd[i] <= 1'b0;
          else if (!spec[i]) begin
            val[i] <= 1'b0;
            isd[i] <= 1'b0;
          end
        end
        if (kld[i]) begin
          val[i] <= 1'b0;
          isd[i] <= 1'b0;
        end
      end
      for (int s = 0; s < DW; s++)
      if (enq_v[s]) begin
        val[ix[s]] <= 1'b1;
        isd[ix[s]] <= 1'b0;
        hw[ix[s]] <= enq_head[s];
        hok[ix[s]] <= ~enq_head[s];
        rdy[ix[s]] <= enq_rdy[s];
        ldv[ix[s]] <= enq_ldv[s];
        older[ix[s]] <= val;
        for (int i = 0; i < N; i++) if (i != int'(ix[s])) older[i][ix[s]] <= 1'b0;
        for (int k = 0; k < s; k++) if (enq_v[k]) older[ix[s]][ix[k]] <= 1'b1;
      end
    end
  end
  always_ff @(posedge clk)
    for (int s = 0; s < DW; s++)
      if (enq_v[s]) begin
        pl[ix[s]]  <= enq_pl[s];
        rob[ix[s]] <= enq_rob[s];
        cls[ix[s]] <= enq_cls[s];
        tag[ix[s]] <= enq_tag[s];
      end
endmodule
