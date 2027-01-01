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
// lv_frontend : instruction fetch and decode, stages F0 to D
//
//   F0  next-PC selection, table/array addresses
//   F1  SRAM access, ITLB; the next-block table gives the address of the next fetch
//   F2  the SRAM outputs are in registers: tag check, way select, push into the instruction buffer;
//       branch prediction, which corrects the choice of the next-block table
//   D   extract DW instructions from the buffer, expand RVC, decode
//
// Units inside: branch prediction (lv_bpu), I-cache (lv_icache), first-level TLB (lv_tlb), memory
// protection (lv_pmp), instruction buffer (lv_ibuf) and, for each instruction of a group, an
// expander (lv_rvc) and a decoder (lv_decode).
//
// F1 always holds the address of the next block.  The SRAMs keep their read data for one cycle
// only: as long as the block cannot go on to F2, its address is issued again, so that in every
// cycle the data are there to be taken.
//
// Redirects come from the back end (be_rd) and, with lower priority, from the check before renaming
// (dc_rd): direct jumps, and branches that only the direction tables know (late).  A page fault,
// access fault or bus error goes through the buffer with the instruction and only becomes an
// exception when that reaches the commit.  A pending interrupt takes the place of the next
// instruction in the same way.  In debug mode every fetch gets the program of the debug module
// instead of the cache.
// ============================================================================
module lv_frontend
  import lv_pkg::*;
#(
    localparam int unsigned NT = 2 * FSB
) (
    input logic clk,
    input logic rst_n,
    input logic [PAW-1:0] dram_end,
    // redirects: backend has priority over the decode-stage check
    input redirect_t be_rd,
    input vpc_t [RAS_N-1:0] cstk,  // return addresses that have retired, for one of the reorder buffer
    input redirect_t dc_rd,
    input bpupd_t bp_upd,
    input bptrn_t [NBR-1:0] bp_trn,
    // machine state
    input logic [1:0] prv,
    input vmctx_t vm,
    input logic fs_off,
    input logic [2:0] frm,
    input cbe_t cbe,
    input logic tvm,
    tw,
    tsr,
    input pmpe_t [PMP_N-1:0] pmp,
    input logic int_pend,
    input logic dbg,  // debug mode: every fetch gets the debug program
    input logic [2:0][127:0] dbg_prog,
    input logic fencei,
    input logic tlb_flush,
    // ITLB miss service
    output logic mmu_req,
    output logic [26:0] mmu_vpn,
    input logic mmu_ack,
    input logic mmu_done,
    input logic mmu_flt,
    input logic [4:0] mmu_cause,
    input logic mmu_fill,
    input tlbe_t mmu_ent,
    // decoded instructions
    output logic [DW-1:0] o_v,
    output dec_t [DW-1:0] o_d,
    input logic [DW-1:0] o_take,
    // AXI read
    output logic ar_valid,
    input logic ar_ready,
    output logic [PAW-1:0] ar_addr,
    output logic [FBW-1:0] ar_id,
    input logic r_valid,
    input logic [FBW-1:0] r_id,
    input logic [127:0] r_data,
    input logic r_err,
    input logic r_last,
    output logic ev_icmiss,
    output ev_fe_t ev_fe,
    // SRAM macros
    output ic_tag_req_t ic_tag_req,
    input ic_tag_rd_t ic_tag_rd,
    output ic_dat_req_t ic_dat_req,
    input ic_dat_rd_t ic_dat_rd,
    output btb_req_t btb_req,
    input btb_rd_t btb_rd,
    output bht_req_t bht_req,
    input bht_rd_t bht_rd,
    output tage_req_t tage_req,
    input tage_rd_t tage_rd
);
  redirect_t rd;
  assign rd = be_rd.valid ? be_rd : dc_rd;

  // -------------------------------------------------------------- fetch pipe
  logic f1_rd, f1_np, f2_v, f2_np;  // f1_rd: the SRAMs are being read for the block in F1
  logic f2_fxd;  // F1 has got the right successor of the block in F2
  vpc_t
      f1_pc,
      f2_pc,
      f1_pcb,
      f2_pcb;  // f1_pcb, f2_pcb: copies of f1_pc and f2_pc that stand at the branch target buffer
  logic halt, twait, stop;  // stopped after a fault / ITLB miss
  logic f0_fire, park;
  vpc_t f0_pc, f1_npc;
  logic f1_go, f1_adv, f2_done, f2_replay;
  bpmeta_t f2_meta;
  logic    un;  // new entries of the direction tables count
  logic    hold;  // a write of the BTB needs this cycle
  logic    arr_busy;
  logic push_rdy, push_near;

  logic f2_miss_tlb, f2_flt;
  logic [ 4:0] f2_cause;
  logic [27:0] f2_ppn;
  logic f2_hit, f2_err;
  logic [FSB-1:0][127:0] f2_data;
  logic                  f2_two;

  logic [   26:0]        mmu_vpn_q;
  logic                  rq_old;  // walk started before the last redirect

  // ITLB fault replay register (a completed walk that ended in a fault)
  logic                  fr_v;
  logic [   26:0]        fr_vpn;
  logic [    4:0]        fr_cause;

  // F0.  The prediction and the hit of F2 are the latest signals of the fetch loop and have to reach all
  // memories, so the choice between the prepared addresses is made only once.
  logic [NT:0] f2_sel, f2_fix, fix;
  vpc_t [NT-1:0]          f2_tgt;
  vpc_t                   f2_seq;
  logic [NT-1:0][PSW-1:0] f2_off;
  logic [NT+3:0]          f0_sel;
  assign stop = halt | twait;
  logic f2_ok;  // the prediction of F2 counts
  assign f2_ok = f2_v & ~f2_fxd & ~f2_miss_tlb & ~f2_flt;
  assign fix = f2_fix & {(NT + 1) {f2_ok}};
  assign f1_go = f1_rd & ~stop & (~f2_v | f2_done);
  assign f1_adv = f0_sel[1];
  // All that comes with the block to F2 is taken without a look at the prediction and the redirect, which are late and
  // would have to reach thousands of registers.  If they stop F1, F2 is done or cancelled: nobody needs its data.
  logic f1_cap;
  assign f1_cap = f1_go;
  // The data of the cache do not even wait for the hit of F2.  If F2 stays although the buffer has room, it has missed: its tags
  // stay, so it cannot hit in the arrays any more and gets its data from the fill buffer.
  logic f1_dcap;
  assign f1_dcap = f1_rd & ~stop & (~f2_v | push_rdy);
  assign f0_sel = {
    rd.valid, {(NT + 1) {~rd.valid}} & fix, {2{~rd.valid & ~(|fix)}} & {f1_go, ~f1_go}
  };
  // The memories have selections of their own (lv_f0mux), from the same candidates.
  vpc_t [NT+3:0] f0_cand;
  assign f0_cand = {rd.pc, f2_tgt, f2_seq, f1_npc, f1_pc};
  lv_aomux #(
      .N(NT + 4),
      .W(VAW)
  ) u_f0pc (
      .sel(f0_sel),
      .d  (f0_cand),
      .y  (f0_pc)
  );
  // Data read now could not be taken in the next cycle: the instruction buffer is too full for the block in F2.
  assign park    = f2_v & ~push_rdy & ~push_near;
  assign f0_fire = ~arr_busy & (rd.valid | ~(stop | f2_replay | park | hold));

  // The ITLB lookup is valid for f1_pc
  logic itlb_hit, i_nc, i_frhit;
  logic [27:0] itlb_ppn;
  assign i_nc    = f1_pc[39] != f1_pc[38];
  assign i_frhit = fr_v & (fr_vpn == f1_pc[38:12]);
  logic ivm;
  assign ivm = vm.vm & (prv != PRV_M);
  lv_tlb #(
      .N(ITLB_N)
  ) u_itlb (
      .clk,
      .rst_n,
      .flush  (tlb_flush),
      .lk_v   (f1_rd & ivm),
      .lk_vpn (f1_pc[38:12]),
      .lk_acc (ACC_X),
      .lk_prv (prv),
      .lk_sum (1'b0),
      .lk_mxr (1'b0),
      .lk_asid(vm.asid),
      .lk_hit (itlb_hit),
      .lk_ppn (itlb_ppn),
      .lk_nc  (),              // instructions always come through their cache
      .fill_v (mmu_fill),
      .fill   (mmu_ent)
  );

  assign f2_done   = f2_v & ~f2_miss_tlb & (f2_flt | f2_hit) & push_rdy;
  assign f2_replay = f2_v & f2_miss_tlb;

  logic [PAW-1:0] f2_pa;
  logic f2_pma_bad, f2_pmp_bad, f2_look;
  assign f2_pa      = {f2_ppn, f2_pc[11:0]};
  assign f2_pma_bad = ~pa_cacheable(f2_pa, dram_end);
  assign f2_look    = f2_v & ~f2_miss_tlb & ~f2_flt & ~dbg;
  // Such an address is never in the cache.  The range check is late, so the access fault is taken one
  // cycle later from a register and stays out of the hit decision.
  // A page that the memory protection forbids can be in the cache.  If it hits, every halfword of the block is marked as
  // faulting on its way into the instruction buffer (push_deny is too late to change their number); if not, the fault comes
  // one cycle later, too, and the miss is withdrawn in that cycle, before its request is on the bus.
  lv_pmp u_pmp (
      .pmp,
      .ppn (f2_ppn),
      .m   (prv == PRV_M),
      .x   (1'b1),
      .r   (1'b0),
      .w   (1'b0),
      .deny(f2_pmp_bad)
  );
  logic f2_pma_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) f2_pma_q <= 1'b0;
    else f2_pma_q <= f2_look & (f2_pma_bad | f2_pmp_bad) & ~f2_done & ~rd.valid;
  logic [27:0] f1_ppn;
  assign f1_ppn = ivm ? itlb_ppn : f1_pc[39:12];

  logic push_v, push_flt, push_deny;
  logic [4:0] push_cause;
  logic       ic_hit;
  assign f2_hit    = ic_hit | f2_pma_q | dbg;
  assign push_v    = f2_done & ~rd.valid;
  assign push_flt  = f2_flt | f2_pma_q | f2_err;
  assign push_deny = ~f2_flt & ~dbg & f2_pmp_bad;
  // the cache delivers zero for the addresses of the debug program
  logic [FSB-1:0][127:0] push_data;
  for (genvar k = 0; k < FSB; k++) begin : g_dbg
    logic [1:0] n;
    assign n = f2_pc[5:4] + 2'(k);
    lv_aomux #(
        .N(5),
        .W(128)
    ) u_dbg (
        .sel({1'b1, {4{dbg}} & (4'd1 << n)}),
        .d  ({f2_data[k], {4{32'h0010_0073}}, dbg_prog}),
        .y  (push_data[k])
    );
  end
  assign push_cause = f2_flt ? f2_cause : EXC_IACCESS;

  lv_dup #(
      .W(VAW)
  ) u_f1pc (
      .clk,
      .rst_n,
      .d((rd.valid | ~f2_replay) ? f0_pc : f2_pc),
      .q(f1_pcb)
  );
  lv_dup #(
      .W(VAW)
  ) u_f2pc (
      .clk,
      .rst_n,
      .d(f1_cap ? f1_pc : f2_pc),
      .q(f2_pcb)
  );
`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (rst_n)
      a_f2pc :
      assert (f2_pcb == f2_pc && f1_pcb == f1_pc)
      else $error("copies of f1_pc and f2_pc");
  a_sel :
  assert property (@(posedge clk) disable iff (!rst_n) $onehot(f0_sel))
  else $error("selection of the next address");
  a_cap :  // what F1 brings without going on is not used
  assert property (@(posedge clk) disable iff (!rst_n) f1_cap && !f1_adv |=> !f2_v)
  else $error("F2 lost its data");
`endif
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f1_rd <= 1'b0;
      f1_np <= 1'b0;
      f1_pc <= '0;
      f2_v <= 1'b0;
      f2_np <= 1'b0;
      f2_fxd <= 1'b0;
      f2_pc <= '0;
      halt <= 1'b1;
      twait <= 1'b0;
      f2_miss_tlb <= 1'b0;
      f2_flt <= 1'b0;
      f2_cause <= '0;
      f2_ppn <= '0;
      fr_v <= 1'b0;
      fr_vpn <= '0;
      fr_cause <= '0;
    end else begin
      // ---- F0 -> F1
      f1_rd <= f0_fire;
      if (rd.valid | ~f2_replay) f1_pc <= f0_pc;
      else f1_pc <= f2_pc;
      if (rd.valid) f1_np <= rd.nopred;
      else if (f2_replay) f1_np <= f2_np;
      else if ((|fix) | f1_adv) f1_np <= 1'b0;
      // ---- F1 -> F2
      if (f1_cap) begin
        f2_pc       <= f1_pc;
        f2_np       <= f1_np;
        f2_ppn      <= f1_ppn;
        f2_miss_tlb <= ivm & ~i_nc & ~itlb_hit & ~i_frhit;
        f2_flt      <= ivm & (i_nc | (~itlb_hit & i_frhit));
        f2_cause    <= i_nc ? EXC_IPAGE : fr_cause;
      end
      if (f1_adv) begin
        f2_v   <= 1'b1;
        f2_fxd <= 1'b0;
      end else begin
        if (rd.valid | f2_replay | f2_done) f2_v <= 1'b0;
        if (|fix) f2_fxd <= 1'b1;
      end
      // ---- stop fetching behind a fault
      if (rd.valid) halt <= rd.park;
      else if (push_v & (push_flt | push_deny)) halt <= 1'b1;
      if (rd.valid) twait <= 1'b0;
      else if (f2_replay) twait <= 1'b1;
      else if (mmu_done) twait <= 1'b0;
      // ---- fault register
      if (be_rd.valid | tlb_flush) fr_v <= 1'b0;
      else if (mmu_done & mmu_flt & ~rq_old) begin
        fr_v <= 1'b1;
        fr_vpn <= mmu_vpn_q;
        fr_cause <= mmu_cause;
      end
    end
  end

  // ITLB miss request
  logic rq_v, rq_busy;
  assign mmu_req = rq_v;
  assign mmu_vpn = mmu_vpn_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rq_v <= 1'b0;
      rq_busy <= 1'b0;
      rq_old <= 1'b0;
      mmu_vpn_q <= '0;
    end else begin
      if (be_rd.valid | tlb_flush) rq_old <= 1'b1;
      if (mmu_ack) begin
        rq_v <= 1'b0;
        rq_busy <= 1'b1;
      end
      if (mmu_done) rq_busy <= 1'b0;
      if (f2_replay & ~rd.valid & ~rq_v & ~(rq_busy & ~mmu_done)) begin
        rq_v <= 1'b1;
        rq_old <= tlb_flush;
        mmu_vpn_q <= f2_pc[38:12];
      end
    end

  // -------------------------------------------------------- branch prediction
  lv_bpu u_bpu (
      .clk,
      .rst_n,
      .f0_fire,
      .f0_sel,
      .f0_cand,
      .f0_pc,
      .rd,
      .cstk,
      .f1_pc,
      .f1_pcb,
      .f1_nopred(f1_np),
      .f1_go,
      .f1_adv,
      .f1_npc,
      .f2_pc,
      .f2_pcb,
      .f2_replay,
      .f2_ok,
      .f2_done  (f2_done & ~f2_flt),
      .f2_sel,
      .f2_fix,
      .f2_tgt,
      .f2_seq,
      .f2_two,
      .f2_off,
      .f2_meta,
      .un,
      .hold,
      .upd      (bp_upd),
      .trn_i    (bp_trn),
      .btb_req,
      .btb_rd,
      .bht_req,
      .bht_rd,
      .tage_req,
      .tage_rd
  );

  // -------------------------------------------------------------- performance
  logic ic_pf, ic_nobuf, ic_wait;
  assign ic_wait = f2_look & ~ic_hit & ~f2_pma_bad & ~f2_pma_q & ~rd.valid;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ev_fe <= '0;
    else
      ev_fe <= '{
          fetch: push_v & ~push_flt,
          pf: ic_pf,
          ic_wait: ic_wait,
          ic_nobuf: ic_nobuf,
          ib_full: f2_v & ~f2_miss_tlb & ~push_rdy & ~rd.valid,
          tlb: f2_replay & ~rd.valid,
          tlb_wait: twait,
          fix: (|fix) & ~rd.valid
      };

  // -------------------------------------------------------------------- cache
  logic [NT+3:0][7:0] f0_cix;  // index part of the candidates
  always_comb
    for (int i = 0; i < NT + 4; i++) begin
      vpc_t c;
      c         = f0_cand[i];
      f0_cix[i] = c[11:4];
    end
  lv_icache u_ic (
      .clk,
      .rst_n,
      .inval    (fencei),
      .f0_fire,
      .f0_idle  (park | stop),
      .f0_cix,
      .rdv      (rd.valid),
      .f2_ok,
      .f2_fix,
      .f1_go,
      .arr_busy,
      .f1_adv,
      .f1_cap,
      .f1_dcap,
      .f1_pa    ({f1_ppn, f1_pc[11:6]}),
      .f2_lookup(f2_look),
      .f2_nc    (f2_pma_bad | f2_pma_q),
      .f2_deny  (f2_pma_q),
      .f2_kill  (rd.valid),
      .f2_pa,
      .f2_hit   (ic_hit),
      .f2_err,
      .f2_data,
      .ar_valid,
      .ar_ready,
      .ar_addr,
      .ar_id,
      .r_valid,
      .r_id,
      .r_data,
      .r_err,
      .r_last,
      .ev_miss  (ev_icmiss),
      .ev_pf    (ic_pf),
      .ev_nobuf (ic_nobuf),
      .tag_req  (ic_tag_req),
      .tag_rd   (ic_tag_rd),
      .dat_req  (ic_dat_req),
      .dat_rd   (ic_dat_rd)
  );

`ifndef SYNTHESIS
  // a fetch that waits in F2 keeps its prediction: its successor is chosen in the first cycle, its end in the last one
  logic          ck_w;
  logic [  NT:0] ck_sel;
  vpc_t [NT-1:0] ck_tgt;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ck_w   <= 1'b0;
      ck_sel <= '0;
      ck_tgt <= '0;
    end else begin
      ck_w   <= f2_v & ~f2_done & ~f2_replay & ~rd.valid;
      ck_sel <= f2_sel;
      ck_tgt <= f2_tgt;
      if (ck_w)
        a_hold :
        assert (f2_sel == ck_sel && f2_tgt == ck_tgt)
        else $error("the prediction of a waiting fetch has changed");
    end
  // no instruction miss reads a page that is not executable
  pmpe_t [PMP_N-1:0] ck_pmp;
  logic ck_m, ck_v, ck_deny;
  lv_pmp u_ck (
      .pmp (ck_pmp),
      .ppn (ar_addr[PAW-1:12]),
      .m   (ck_m),
      .x   (1'b1),
      .r   (1'b0),
      .w   (1'b0),
      .deny(ck_deny)
  );
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ck_v   <= 1'b0;
      ck_m   <= 1'b0;
      ck_pmp <= '0;
    end else begin
      ck_v   <= u_ic.alloc;
      ck_m   <= prv == PRV_M;
      ck_pmp <= pmp;
      if (ck_v & ar_valid & (ar_id == u_ic.dem))
        a_pmp :
        assert (!ck_deny)
        else $error("instruction miss in a protected page");
    end
`endif

  // ------------------------------------------------------- instruction buffer
  logic [DW-1:0] b_v, b_is32, b_flt, b_flt2, b_bogus;
  logic    [DW-1:0][31:0] b_raw;
  vpc_t    [DW-1:0]       b_pc;
  logic    [DW-1:0][ 4:0] b_cause;
  brinfo_t [DW-1:0]       b_bi;
  // Two-entry FIFO in front of the decoders.  Groups move as a whole, and whether
  // the instruction buffer may pop depends on a register only.
  typedef struct packed {
    logic [DW-1:0]       v,     is32, flt, flt2, bogus;
    logic [DW-1:0][31:0] raw;
    vpc_t [DW-1:0]       pc;
    logic [DW-1:0][4:0]  cause;
    brinfo_t [DW-1:0]    bi;
  } xg_t;
  xg_t x_d, xh;
  xg_t [1:0] xq;
  logic x_wp, x_rp, x_push, x_pop;
  logic [1:0] x_cnt;

  lv_ibuf u_ib (
      .clk,
      .rst_n,
      .flush    (rd.valid),
      .push_rdy,
      .push_near,
      .push_try (f2_v),
      .push_v,
      .push_data,
      .push_pc  (f2_pc),
      .push_two (f2_two),
      .push_sel (f2_sel),
      .push_off (f2_off),
      .push_meta(f2_meta),
      .push_flt,
      .push_deny,
      .push_cause,
      .o_v      (x_d.v),
      .o_raw    (x_d.raw),
      .o_is32   (x_d.is32),
      .o_pc     (x_d.pc),
      .o_flt    (x_d.flt),
      .o_flt2   (x_d.flt2),
      .o_cause  (x_d.cause),
      .o_bogus  (x_d.bogus),
      .o_bi     (x_d.bi),
      .o_rdy    (~x_cnt[1])
  );

  assign x_push = x_d.v[0] & ~x_cnt[1];
  assign x_pop  = o_take[0];
  assign xh     = xq[x_rp];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      x_wp  <= 1'b0;
      x_rp  <= 1'b0;
      x_cnt <= '0;
    end else if (rd.valid) begin
      x_wp  <= 1'b0;
      x_rp  <= 1'b0;
      x_cnt <= '0;
    end else begin
      x_wp  <= x_wp ^ x_push;
      x_rp  <= x_rp ^ x_pop;
      x_cnt <= x_pop ? x_cnt - 2'(!x_push) : x_cnt + 2'(x_push);  // x_pop is late and only chooses
    end
  always_ff @(posedge clk)
    if (~x_cnt[1])
      xq[x_wp] <= x_d;  // the entry is free, x_push only makes it valid
  assign b_v = xh.v & {DW{x_cnt != 0}};
  assign b_is32 = xh.is32;
  assign b_flt = xh.flt;
  assign b_flt2 = xh.flt2;
  assign b_bogus = xh.bogus;
  assign b_raw = xh.raw;
  assign b_pc = xh.pc;
  assign b_cause = xh.cause;
  assign b_bi = xh.bi;

  // ------------------------------------------------------------------ decode
  dec_t [DW-1:0] dd;
  for (genvar s = 0; s < DW; s++) begin : g_dec
    logic [31:0] cx, ix;
    logic cill;
    lv_rvc u_rvc (
        .c  (b_raw[s][15:0]),
        .x  (cx),
        .ill(cill)
    );
    assign ix = b_is32[s] ? b_raw[s] : cx;
    lv_decode u_dec (
        .i      (ix),
        .c      (b_raw[s]),
        .rvc_ill(~b_is32[s] & cill),
        .rvc    (~b_is32[s]),
        .prv,
        .fs_off,
        .frm,
        .tvm,
        .tw,
        .tsr,
        .cbe,
        .d      (dd[s])
    );
  end

  // The direction tables know branches that the BTB does not have, for example the third taken one in a block of 16 bytes.  The
  // rename stage has the target, as that of a direct jump, and follows such a branch if it is a conditional one.
  logic [DW-1:0] late;
  always_comb
    for (int s = 0; s < DW; s++) begin
      logic [TG_N-1:0] tv, tc;
      for (int t = 0; t < TG_N; t++) begin
        tv[t] = b_bi[s].th[t] & tg_use(b_bi[s].tu[t], un, b_bi[s].tc[t]);
        tc[t] = b_bi[s].tc[t][2];
      end
      late[s] = BR_LATE & ~b_bi[s].taken & ~b_bi[s].btb_hit & tg_dir(tv, tc, b_bi[s].ctr[1]);
    end

  always_comb begin
    o_v = b_v;
    for (int s = 0; s < DW; s++) begin
      o_d[s]       = dd[s];
      o_d[s].pc    = b_pc[s];
      o_d[s].bi    = b_bi[s];
      o_d[s].bi.ty = dd[s].ty;
      o_d[s].late  = late[s];
      o_d[s].bogus = b_bogus[s];
      if (b_flt[s] | (s == 0 && int_pend)) begin
        o_d[s]          = '0;
        o_d[s].pc       = b_pc[s];
        o_d[s].bi       = b_bi[s];
        o_d[s].bi.taken = 1'b0;
        o_d[s].fu       = FU_NONE;
        o_d[s].exc      = 1'b1;
        o_d[s].cause    = (s == 0 && int_pend) ? EXC_INTR : b_cause[s];
        o_d[s].tval_p2  = b_flt2[s];
      end
    end
    if (int_pend) o_v &= DW'(1);
  end
endmodule
