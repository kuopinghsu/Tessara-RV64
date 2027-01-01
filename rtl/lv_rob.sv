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
// lv_rob : reorder buffer and commit control
//
// Holds the instructions from dispatch to commit in program order, up to ROB_N, with what the
// commit needs: PC, result register, the physical register that it replaces, and FP flags.  The
// units report through NCP ports that an instruction has finished.
//
//   * DW dispatches and DW commits per cycle; only the oldest instruction can cause an event
//   * of all exceptions reported so far only the oldest one is kept, with its cause and value
//   * traps, interrupts, xRET, serialising instructions and memory-order replays are all handled
//     when the instruction reaches the head:
//       cycle c    head is examined, event registered
//       cycle c+1  the whole pipeline is killed, CSRs updated
//       cycle c+2  fetch redirect
//   * a mispredicted branch does not wait for that: it kills everything that is younger at once
//     (kill)
//   * single step and halt for the debug module
//   * commit trace for the comparison with Spike, only in simulation
// ============================================================================
module lv_rob
  import lv_pkg::*;
#(
    parameter int unsigned NCP = 8,
    parameter int unsigned NFF = 1  // ports for FP flags
) (
    input logic clk,
    input logic rst_n,
    input vpc_t boot_pc,
    // dispatch
    output logic [DW-1:0] rdy,  // room for one, two ...
    output rob_t [DW-1:0] dp_rob,
    input logic [DW-1:0] dp_v,
    input logic [DW-1:0] dp_p,  // slot is occupied (early)
    input ren_t [DW-1:0] dp,
    input logic [DW-1:0] dp_done,  // nothing left to execute
    // completion
    input logic [NCP-1:0] cp_v,
    input rob_t [NCP-1:0] cp_rob,
    input logic [NFF-1:0] ff_v,
    input rob_t [NFF-1:0] ff_rob,
    input logic [NFF-1:0][4:0] ff_flags,
    input logic rp_v,  // memory order violation
    input rob_t rp_rob,
    input excrep_t ex_ls,  // load/store exception
    input excrep_t ex_csr,  // CSR access exception
    // branch kill
    input logic br_kill,
    input rob_t br_rob,
    input logic [NBR-1:0] br_killn,  // for each branch unit
    input rob_t [NBR-1:0] br_robn,
    output kill_t kill,
    // head
    output rob_t head,
    output logic head_v,
    output logic [4:0] head_rd,
    // commit
    output logic [DW-1:0] c_v,  // instruction retires
    output logic [DW-1:0] c_rdv,
    c_fp,
    output logic [DW-1:0][4:0] c_rd,
    output logic [DW-1:0][PRW-1:0] c_pd,
    c_pold,
    output logic [DW-1:0] c_ld,
    c_st,
    output logic c_ffv,
    output logic [4:0] c_fflags,
    output logic c_fpdirty,
    // event (cycle c+1)
    output logic ev_v,
    output logic ev_trap,
    output logic ev_int,  // interrupt marker reached the head
    output logic ev_brk,  // the trap is an ebreak
    output logic ev_stp,  // the instruction behind a single step has reached the head
    output logic ev_xret,
    ev_xret_m,
    output logic [4:0] ev_cause,
    output logic [63:0] ev_tval,
    output vpc_t ev_pc,
    input vpc_t ev_tgt,  // from the CSR unit, same cycle
    input logic ev_take,  // trap/xRET redirects to ev_tgt
    input logic ev_park,  // debug mode: stop fetching
    input logic step,  // commit one instruction, then report ev_stp with the next one
    output logic stp,  // ... it has committed: nothing else may start
    input logic dbg_rv,  // start fetching at dbg_rpc
    input vpc_t dbg_rpc,
    output redirect_t rd,  // cycle c+2
    output vpc_t [RAS_N-1:0] cstk,  // return addresses of the calls that have retired, for rd
    // performance events
    output logic pe_replay,
    output ev_rob_t ev_rob,
    output trace_t [DW-1:0] trace
);
  localparam int unsigned N = ROB_N;
  typedef struct packed {
    vpc_t           pc;
    logic           rvc;
    logic           rd_v,  rd_fp;
    logic [4:0]     rd;
    logic [PRW-1:0] pd,    pold;
    logic           ld,    st;
    logic           flush, xret,  xret_m;
    logic [1:0]     cf;                    // see cf_of
  } pl_t;
  // For the events: 0 neither branch nor jump, 1 one of them, 2 a call, 3 a return
  function automatic logic [1:0] cf_of(input dec_t d);
    case (d.ty)
      BT_CALL: return 2'd2;
      BT_RET:  return 2'd3;
      default: return {1'b0, (d.fu == FU_BRU) | d.is_jal};
    endcase
  endfunction

  pl_t         pl   [0:N-1];
  logic [31:0] tinst[0:N-1];
  logic [N-1:0] done, exc, rply;
  logic [4:0] ffl[0:N-1];
  rob_t hd, tl;
  logic [ROB_W:0] cnt;
  assign cnt = tl - hd;
  // registered: allocations of this cycle count, commits of this cycle do not.  Slots are used in order, so the
  // late strobes only select a prepared comparison.
  logic [DW:0] dn;  // dispatched in this cycle, one-hot
  always_comb for (int k = 0; k <= DW; k++) dn[k] = $countones(dp_v) == k;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) rdy <= '1;
    else
      for (int n = 0; n < DW; n++) begin
        logic x;
        x = 1'b0;
        for (int k = 0; k <= DW; k++) x |= dn[k] & (cnt <= (ROB_W + 1)'(N - 1 - n - k));
        rdy[n] <= x;
      end
  assign head   = hd;
  assign head_v = (cnt != 0) & ~stp;
  always_comb begin  // a slot never goes without those before it
    rob_t x;
    x = tl;
    for (int s = 0; s < DW; s++) begin
      dp_rob[s] = x;
      x = x + (ROB_W + 1)'(dp_p[s]);
    end
  end

  // The decision to dispatch is late, and the entries are many.  So the slots write their entries whether they go or not, as long as
  // there is room: the entries behind the tail are free, nobody reads them, and the slot that goes writes the same place again.
  logic [DW-1:0] dp_w;
  always_comb begin
    logic [DW-1:0] o;  // number of older slots, one-hot
    o = DW'(1);
    for (int s = 0; s < DW; s++) begin
      dp_w[s] = dp_p[s] & (|(o & rdy));
      o = dp_p[s] ? o << 1 : o;
    end
  end

  // ------------------------------------------------------------------- commit
  logic [DW-1:0][ROB_W-1:0] h;
  pl_t  [DW-1:0]            p;
  logic ok0, ev0;
  assign head_rd = p[0].rd;
  always_comb
    for (int s = 0; s < DW; s++) begin
      h[s] = hd[ROB_W-1:0] + ROB_W'(s);
      p[s] = pl[h[s]];
    end
  assign ok0 = (cnt != 0) & done[h[0]] & ~ev_v & ~stp;
  assign ev0 = (ok0 & (exc[h[0]] | rply[h[0]] | p[0].flush | p[0].xret)) | (stp & (cnt != 0) & ~ev_v);
  // a trap counts as the step, too: the next instruction is the first one of the handler
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) stp <= 1'b0;
    else if (~step) stp <= 1'b0;
    else if (c_v[0] | (ev_v & ev_take)) stp <= 1'b1;
  always_comb begin
    logic go;  // the instruction before retires and nothing happens behind it
    go = ok0;
    for (int s = 0; s < DW; s++) begin
      go = go & ~exc[h[s]] & ~rply[h[s]];
      if (s > 0) go = go & (cnt > (ROB_W + 1)'(s)) & done[h[s]] & ~step & ~p[s].flush & ~p[s].xret;
      c_v[s] = go;
      go     = go & ~p[s].flush & ~p[s].xret;
    end
  end

  always_comb begin
    c_fflags  = '0;
    c_fpdirty = 1'b0;
    for (int s = 0; s < DW; s++) begin
      c_rdv[s]  = c_v[s] & p[s].rd_v;
      c_fp[s]   = p[s].rd_fp;
      c_rd[s]   = p[s].rd;
      c_pd[s]   = p[s].pd;
      c_pold[s] = p[s].pold;
      c_ld[s]   = c_v[s] & p[s].ld;
      c_st[s]   = c_v[s] & p[s].st;
      c_fflags |= {5{c_v[s]}} & ffl[h[s]];
      c_fpdirty |= c_rdv[s] & p[s].rd_fp;
    end
    c_ffv = |c_fflags;
    c_fpdirty |= c_ffv;
  end

  // ---------------------------------------------------------- exception record
  // Only the oldest pending exception is remembered.
  excrep_t er, er_n;
  logic [DW-1:0] dp_exc;
  always_comb for (int s = 0; s < DW; s++) dp_exc[s] = dp_v[s] & dp[s].d.exc;
  always_comb begin
    er_n = er;
    if (er.v && is_killed(kill, er.rob)) er_n.v = 1'b0;
    if (ex_csr.v && (!er_n.v || rob_younger(er_n.rob, ex_csr.rob))) er_n = ex_csr;
    if (ex_ls.v && (!er_n.v || rob_younger(er_n.rob, ex_ls.rob))) er_n = ex_ls;
    if (!er_n.v)
      for (int s = DW - 1; s >= 0; s--)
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
  logic [RAS_W-1:0] cras, cras_n;
  logic [DW-1:0][RAS_W-1:0] cpos;  // behind each instruction
  always_comb begin
    cras_n = cras;
    for (int s = 0; s < DW; s++) begin
      cras_n  = cras_n + RAS_W'(c_v[s] & (p[s].cf == 2'd2)) - RAS_W'(c_v[s] & (p[s].cf == 2'd3));
      cpos[s] = cras_n;
    end
  end
  // The stack in lv_bpu is that of the fetch.  Calls behind an instruction that starts the pipeline again have written over it by the
  // time rd comes, so rd needs the contents as well as the position.
  if (RAS_COPY) begin : g_stk
    logic [DW-1:0] w;
    logic [DW-1:0][RAS_W-1:0] wp;
    vpc_t [DW-1:0] wa;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        w <= '0;
        cstk <= '0;
      end else begin
        for (int s = 0; s < DW; s++) w[s] <= c_v[s] & (p[s].cf == 2'd2);
        for (int s = 0; s < DW; s++) if (w[s]) cstk[wp[s]] <= wa[s];
      end
    always_ff @(posedge clk)
      for (int s = 0; s < DW; s++) begin
        wp[s] <= cpos[s];
        wa[s] <= p[s].pc + (p[s].rvc ? 40'd2 : 40'd4);
      end
  end else begin : g_nostk
    assign cstk = '0;
  end
  vpc_t nxt;
  assign kill.all   = ev_v;
  assign kill.valid = br_kill;
  assign kill.rob   = br_rob;
  assign kill.bv    = br_killn;
  assign kill.br    = br_robn;
  assign nxt        = ev_pc + (evr_rvc ? 40'd2 : 40'd4);
  assign pe_replay  = ev_v & evr_rply;
  always_comb begin
    for (int s = 0; s < DW; s++) begin
      ev_rob.br[s]  = c_v[s] & (|p[s].cf);
      ev_rob.ret[s] = c_v[s] & (&p[s].cf);
      ev_rob.fp[s]  = c_rdv[s] & p[s].rd_fp;
    end
    ev_rob.empty   = cnt == 0;
    ev_rob.head_ld = (cnt != 0) & ~done[h[0]] & p[0].ld;
    ev_rob.restart = ev_v & evr_flush & ~ev_trap & ~ev_int & ~ev_xret & ~evr_rply;
  end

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
      ev_brk <= 1'b0;
      ev_stp <= 1'b0;
    end else begin
      er      <= er_n;
      ev_v    <= ev0;
      ev_trap <= ev0 & exc[h[0]] & (er.cause != EXC_INTR) & ~stp;
      ev_brk  <= er.cause == EXC_BREAK;
      ev_int  <= ev0 & ((exc[h[0]] & (er.cause == EXC_INTR)) | stp);
      ev_stp  <= stp;
      ev_xret <= ev0 & ~exc[h[0]] & p[0].xret & ~stp;
      if (ev0) begin
        ev_xret_m <= p[0].xret_m;
        ev_cause  <= er.cause;
        ev_tval   <= er.tval;
        ev_pc     <= p[0].pc;
        evr_rvc   <= p[0].rvc;
        evr_rply  <= rply[h[0]] & ~exc[h[0]];
        evr_flush <= p[0].flush;
      end
      cras <= cras_n;
      rd   <= '0;
      if (boot) begin
        boot <= 1'b0;
        rd.valid <= 1'b1;
        rd.pc <= boot_pc;
      end else if (dbg_rv) begin
        rd.valid   <= 1'b1;
        rd.pc      <= dbg_rpc;
        rd.ras_v   <= 1'b1;
        rd.ras_ptr <= cras;
      end else if (ev_v) begin
        rd.valid   <= 1'b1;
        rd.park    <= ev_park;
        rd.pc      <= ev_take ? ev_tgt : (ev_int | evr_rply) ? ev_pc : nxt;
        rd.ras_v   <= 1'b1;
        rd.ras_ptr <= cras;
      end
    end
  end

  // ------------------------------------------------------------------ pointers
  logic [$clog2(DW+1)-1:0] nc, nd;
  assign nc = ($clog2(DW + 1))'($countones(c_v));
  assign nd = ($clog2(DW + 1))'($countones(dp_v));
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
      for (int k = 0; k < NCP; k++) if (cp_v[k]) done[cp_rob[k][ROB_W-1:0]] <= 1'b1;
      for (int k = 0; k < NFF; k++) if (ff_v[k]) ffl[ff_rob[k][ROB_W-1:0]] <= ff_flags[k];
      if (rp_v) rply[rp_rob[ROB_W-1:0]] <= 1'b1;
      if (ex_ls.v) begin
        exc[ex_ls.rob[ROB_W-1:0]]  <= 1'b1;
        done[ex_ls.rob[ROB_W-1:0]] <= 1'b1;
      end
      if (ex_csr.v) begin
        exc[ex_csr.rob[ROB_W-1:0]]  <= 1'b1;
        done[ex_csr.rob[ROB_W-1:0]] <= 1'b1;
      end
      for (int s = 0; s < DW; s++)
      if (dp_w[s]) begin
        done[dp_rob[s][ROB_W-1:0]] <= dp_done[s] | dp[s].d.exc;
        exc[dp_rob[s][ROB_W-1:0]]  <= dp[s].d.exc;
        rply[dp_rob[s][ROB_W-1:0]] <= 1'b0;
        ffl[dp_rob[s][ROB_W-1:0]]  <= '0;
      end
    end
  end

  always_ff @(posedge clk)
    for (int s = 0; s < DW; s++)
      if (dp_w[s]) begin
        pl_t e;
        e.pc     = dp[s].d.pc;
        e.rvc    = dp[s].d.rvc;
        e.rd_v   = dp[s].d.rd_v;
        e.rd_fp  = dp[s].d.rd_fp;
        e.rd     = dp[s].d.rd;
        e.pd     = dp[s].pd;
        e.pold   = dp[s].pold;
        e.ld     = dp[s].d.fu == FU_LD;
        e.st     = (dp[s].d.fu == FU_ST) | (dp[s].d.fu == FU_AMO) | (dp[s].d.fu == FU_FENCE);
        e.flush  = dp[s].d.flush;
        e.xret   = dp[s].d.is_xret;
        e.xret_m = dp[s].d.xret_m;
        e.cf     = cf_of(dp[s].d);
        pl[dp_rob[s][ROB_W-1:0]]    <= e;
        tinst[dp_rob[s][ROB_W-1:0]] <= dp[s].d.inst;
      end

  always_comb
    for (int s = 0; s < DW; s++)
      trace[s] = '{
          v: c_v[s],
          pc: {{24{p[s].pc[VAW-1]}}, p[s].pc},
          inst: tinst[h[s]],
          rvc: p[s].rvc,
          rd_v: p[s].rd_v,
          rd_fp: p[s].rd_fp,
          rd: p[s].rd,
          pd: p[s].pd
      };
`ifndef SYNTHESIS
  for (genvar s = 0; s < DW; s++) begin : g_adw
    a_all :  // what goes has written its entry
    assert property (@(posedge clk) disable iff (!rst_n) dp_v[s] |-> dp_w[s]);
    a_free :  // only free entries are written
    assert property (@(posedge clk) disable iff (!rst_n) dp_w[s] |-> ((ROB_W + 1)'(dp_rob[s] - hd) >= cnt && (ROB_W + 1)'(dp_rob[s] - hd) < (ROB_W + 1)'(N)));
  end
`endif
endmodule
