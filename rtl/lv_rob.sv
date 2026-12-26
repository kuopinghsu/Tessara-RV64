// ============================================================================
// Reorder buffer and commit control
//   * two dispatches and two commits per cycle
//   * traps, interrupts, xRET, serialising instructions and memory-order
//     replays are all handled when the instruction reaches the head:
//       cycle c    head is examined, event registered
//       cycle c+1  the whole pipeline is killed, CSRs updated
//       cycle c+2  fetch redirect
// ============================================================================
module lv_rob
  import lv_pkg::*;
(
    input  logic                      clk,
    input  logic                      rst_n,
    input  vpc_t                      boot_pc,
    // dispatch
    output logic                      rdy1,
    rdy2,  // room for one / two
    output rob_t      [ 1:0]          dp_rob,
    input  logic      [ 1:0]          dp_v,
    input  logic                      dp_p0,      // slot 0 is occupied (early)
    input  ren_t      [ 1:0]          dp,
    input  logic      [ 1:0]          dp_done,    // nothing left to execute
    // completion
    input  logic      [ 7:0]          cp_v,
    input  rob_t      [ 7:0]          cp_rob,
    input  logic                      ff_v,
    input  rob_t                      ff_rob,
    input  logic      [ 4:0]          ff_flags,
    input  logic                      rp_v,       // memory order violation
    input  rob_t                      rp_rob,
    input  excrep_t                   ex_ls,      // load/store exception
    input  excrep_t                   ex_csr,     // CSR access exception
    // branch kill
    input  logic                      br_kill,
    input  rob_t                      br_rob,
    output kill_t                     kill,
    // head
    output rob_t                      head,
    output logic                      head_v,
    output logic      [ 4:0]          head_rd,
    // commit
    output logic      [ 1:0]          c_v,        // instruction retires
    output logic      [ 1:0]          c_rdv,
    c_fp,
    output logic      [ 1:0][    4:0] c_rd,
    output logic      [ 1:0][PRW-1:0] c_pd,
    c_pold,
    output logic      [ 1:0]          c_ld,
    c_st,
    output logic                      c_ffv,
    output logic      [ 4:0]          c_fflags,
    output logic                      c_fpdirty,
    // event (cycle c+1)
    output logic                      ev_v,
    output logic                      ev_trap,
    output logic                      ev_int,     // interrupt marker reached the head
    output logic                      ev_xret,
    ev_xret_m,
    output logic      [ 4:0]          ev_cause,
    output logic      [63:0]          ev_tval,
    output vpc_t                      ev_pc,
    input  vpc_t                      ev_tgt,     // from the CSR unit, same cycle
    input  logic                      ev_take,    // trap/xRET redirects to ev_tgt
    output redirect_t                 rd,         // cycle c+2
    // performance events
    output logic                      pe_replay,
    output trace_t    [ 1:0]          trace
);
  localparam int unsigned N = ROB_N;
  typedef struct packed {
    vpc_t           pc;
    logic           rvc;
    logic           rd_v,     rd_fp;
    logic [4:0]     rd;
    logic [PRW-1:0] pd,       pold;
    logic           ld,       st;
    logic           flush,    xret,    xret_m;
    logic           ras_push, ras_pop;
  } pl_t;

  pl_t         pl   [0:N-1];
  logic [31:0] tinst[0:N-1];
  logic [N-1:0] done, exc, rply;
  logic [4:0] ffl[0:N-1];
  rob_t hd, tl;
  logic [ROB_W:0] cnt;
  assign cnt = tl - hd;
  // registered: allocations of this cycle count, commits of this cycle do not
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rdy1 <= 1'b1;
      rdy2 <= 1'b1;
    end else
      case (dp_v)
        2'b00: begin
          rdy1 <= cnt <= (ROB_W + 1)'(N - 1);
          rdy2 <= cnt <= (ROB_W + 1)'(N - 2);
        end
        2'b11: begin
          rdy1 <= cnt <= (ROB_W + 1)'(N - 3);
          rdy2 <= cnt <= (ROB_W + 1)'(N - 4);
        end
        default: begin
          rdy1 <= cnt <= (ROB_W + 1)'(N - 2);
          rdy2 <= cnt <= (ROB_W + 1)'(N - 3);
        end
      endcase
  assign head = hd;
  assign head_v = cnt != 0;
  assign head_rd = p0.rd;
  assign dp_rob[0] = tl;
  assign dp_rob[1] = dp_p0 ? tl + 1'b1 : tl;     // slot 1 never goes without slot 0

  // ------------------------------------------------------------------- commit
  logic [ROB_W-1:0] h0, h1;
  pl_t p0, p1;
  logic ok0, ok1, ev0;
  assign h0 = hd[ROB_W-1:0];
  assign h1 = h0 + 1'b1;
  assign p0 = pl[h0];
  assign p1 = pl[h1];
  assign ok0 = (cnt != 0) & done[h0] & ~ev_v;
  assign ok1 = (cnt > 1) & done[h1];
  assign ev0 = ok0 & (exc[h0] | rply[h0] | p0.flush | p0.xret);
  assign c_v[0] = ok0 & ~exc[h0] & ~rply[h0];
  assign c_v[1] = c_v[0] & ok1 & ~p0.flush & ~p0.xret & ~exc[h1] & ~rply[h1] & ~p1.flush & ~p1.xret;

  always_comb begin
    c_rdv[0]  = c_v[0] & p0.rd_v;
    c_rdv[1]  = c_v[1] & p1.rd_v;
    c_fp      = {p1.rd_fp, p0.rd_fp};
    c_rd      = {p1.rd, p0.rd};
    c_pd      = {p1.pd, p0.pd};
    c_pold    = {p1.pold, p0.pold};
    c_ld      = {c_v[1] & p1.ld, c_v[0] & p0.ld};
    c_st      = {c_v[1] & p1.st, c_v[0] & p0.st};
    c_fflags  = ({5{c_v[0]}} & ffl[h0]) | ({5{c_v[1]}} & ffl[h1]);
    c_ffv     = |c_fflags;
    c_fpdirty = c_ffv | (c_rdv[0] & p0.rd_fp) | (c_rdv[1] & p1.rd_fp);
  end

  // ---------------------------------------------------------- exception record
  // Only the oldest pending exception is remembered.
  excrep_t er, er_n;
  logic [1:0] dp_exc;
  assign dp_exc = {dp_v[1] & dp[1].d.exc, dp_v[0] & dp[0].d.exc};
  always_comb begin
    er_n = er;
    if (er.v && is_killed(kill, er.rob)) er_n.v = 1'b0;
    if (ex_csr.v && (!er_n.v || rob_younger(er_n.rob, ex_csr.rob))) er_n = ex_csr;
    if (ex_ls.v && (!er_n.v || rob_younger(er_n.rob, ex_ls.rob))) er_n = ex_ls;
    if (!er_n.v)
      for (int s = 1; s >= 0; s--)
      if (dp_exc[s]) begin
        er_n.v     = 1'b1;
        er_n.rob   = dp_rob[s];
        er_n.cause = dp[s].d.cause;
        case (dp[s].d.cause)
          EXC_ILLEGAL: er_n.tval = {32'd0, dp[s].d.inst};
          EXC_IPAGE, EXC_IACCESS:
          er_n.tval = {{24{dp[s].d.pc[VAW-1]}}, dp[s].d.pc} + (dp[s].d.tval_p2 ? 64'd2 : 64'd0);
          EXC_BREAK: er_n.tval = {{24{dp[s].d.pc[VAW-1]}}, dp[s].d.pc};
          default: er_n.tval = '0;
        endcase
      end
  end

  // --------------------------------------------------------------------- event
  logic evr_flush, evr_rply, evr_rvc;
  logic boot;
  logic [RAS_W-1:0] cras;
  vpc_t nxt;
  assign kill.all   = ev_v;
  assign kill.valid = br_kill;
  assign kill.rob   = br_rob;
  assign nxt        = ev_pc + (evr_rvc ? 40'd2 : 40'd4);
  assign pe_replay  = ev_v & evr_rply;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ev_v <= 1'b0;
      ev_trap <= 1'b0;
      ev_int <= 1'b0;
      ev_xret <= 1'b0;
      ev_xret_m <= 1'b0;
      ev_cause <= '0;
      ev_tval <= '0;
      ev_pc <= '0;
      evr_flush <= 1'b0;
      evr_rply <= 1'b0;
      evr_rvc <= 1'b0;
      rd <= '0;
      boot <= 1'b1;
      cras <= '0;
      er <= '0;
    end else begin
      er      <= er_n;
      ev_v    <= ev0;
      ev_trap <= ev0 & exc[h0] & (er.cause != EXC_INTR);
      ev_int  <= ev0 & exc[h0] & (er.cause == EXC_INTR);
      ev_xret <= ev0 & ~exc[h0] & p0.xret;
      if (ev0) begin
        ev_xret_m <= p0.xret_m;
        ev_cause  <= er.cause;
        ev_tval   <= er.tval;
        ev_pc     <= p0.pc;
        evr_rvc   <= p0.rvc;
        evr_rply  <= rply[h0] & ~exc[h0];
        evr_flush <= p0.flush;
      end
      for (int s = 0; s < 2; s++) begin
      end
      cras <= cras + RAS_W'(c_v[0] & p0.ras_push) + RAS_W'(c_v[1] & p1.ras_push)
                   - RAS_W'(c_v[0] & p0.ras_pop)  - RAS_W'(c_v[1] & p1.ras_pop);
      rd <= '0;
      if (boot) begin
        boot <= 1'b0;
        rd.valid <= 1'b1;
        rd.pc <= boot_pc;
      end else if (ev_v) begin
        rd.valid   <= 1'b1;
        rd.pc      <= ev_take ? ev_tgt : (ev_int | evr_rply) ? ev_pc : nxt;
        rd.ras_v   <= 1'b1;
        rd.ras_ptr <= cras;
      end
    end
  end

  // ------------------------------------------------------------------ pointers
  logic [1:0] nc, nd;
  assign nc = {1'b0, c_v[0]} + {1'b0, c_v[1]};
  assign nd = {1'b0, dp_v[0]} + {1'b0, dp_v[1]};
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hd   <= '0;
      tl   <= '0;
      done <= '0;
      exc  <= '0;
      rply <= '0;
      for (int i = 0; i < N; i++) ffl[i] <= '0;
    end else begin
      if (kill.all) begin
        hd <= '0;
        tl <= '0;
      end else begin
        hd <= hd + (ROB_W + 1)'(nc);
        tl <= kill.valid ? kill.rob + 1'b1 : tl + (ROB_W + 1)'(nd);
      end
      for (int k = 0; k < 8; k++) if (cp_v[k]) done[cp_rob[k][ROB_W-1:0]] <= 1'b1;
      if (ff_v) ffl[ff_rob[ROB_W-1:0]] <= ff_flags;
      if (rp_v) rply[rp_rob[ROB_W-1:0]] <= 1'b1;
      if (ex_ls.v) begin
        exc[ex_ls.rob[ROB_W-1:0]]  <= 1'b1;
        done[ex_ls.rob[ROB_W-1:0]] <= 1'b1;
      end
      if (ex_csr.v) begin
        exc[ex_csr.rob[ROB_W-1:0]]  <= 1'b1;
        done[ex_csr.rob[ROB_W-1:0]] <= 1'b1;
      end
      for (int s = 0; s < 2; s++)
      if (dp_v[s]) begin
        done[dp_rob[s][ROB_W-1:0]] <= dp_done[s] | dp[s].d.exc;
        exc[dp_rob[s][ROB_W-1:0]]  <= dp[s].d.exc;
        rply[dp_rob[s][ROB_W-1:0]] <= 1'b0;
        ffl[dp_rob[s][ROB_W-1:0]]  <= '0;
      end
    end
  end

  always_ff @(posedge clk)
    for (int s = 0; s < 2; s++)
      if (dp_v[s]) begin
        pl_t e;
        e.pc       = dp[s].d.pc;
        e.rvc      = dp[s].d.rvc;
        e.rd_v     = dp[s].d.rd_v;
        e.rd_fp    = dp[s].d.rd_fp;
        e.rd       = dp[s].d.rd;
        e.pd       = dp[s].pd;
        e.pold     = dp[s].pold;
        e.ld       = dp[s].d.fu == FU_LD;
        e.st       = (dp[s].d.fu == FU_ST) | (dp[s].d.fu == FU_AMO) | (dp[s].d.fu == FU_FENCE);
        e.flush    = dp[s].d.flush;
        e.xret     = dp[s].d.is_xret;
        e.xret_m   = dp[s].d.xret_m;
        e.ras_push = (dp[s].d.ty == BT_CALL);
        e.ras_pop  = (dp[s].d.ty == BT_RET);
        pl[dp_rob[s][ROB_W-1:0]]    <= e;
        tinst[dp_rob[s][ROB_W-1:0]] <= dp[s].d.inst;
      end

  always_comb begin
    trace[0] = '{
        v: c_v[0],
        pc: {{24{p0.pc[VAW-1]}}, p0.pc},
        inst: tinst[h0],
        rvc: p0.rvc,
        rd_v: p0.rd_v,
        rd_fp: p0.rd_fp,
        rd: p0.rd,
        pd: p0.pd
    };
    trace[1] = '{
        v: c_v[1],
        pc: {{24{p1.pc[VAW-1]}}, p1.pc},
        inst: tinst[h1],
        rvc: p1.rvc,
        rd_v: p1.rd_v,
        rd_fp: p1.rd_fp,
        rd: p1.rd,
        pd: p1.pd
    };
  end
  wire unused = &{1'b0, evr_flush};
endmodule
