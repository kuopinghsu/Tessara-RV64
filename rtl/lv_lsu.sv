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
// lv_lsu : load/store unit with load queue, store queue, data TLB and D-cache
//
//   RR   base register read (outside) / internal operations wait one stage
//   M1   address generation, cache arrays addressed, consumers woken
//   M2   DTLB, SRAM access, store-queue search on untranslated bits
//   M3   tag check, store-queue data merge, alignment -> result
//   M4   write-back, miss allocation, queue state, ordering check
//
// There are two pipelines.  Port 0 takes every kind of operation, port 1 only loads from the issue
// queue.  A load of port 1 that ends with an exception, or that loses the miss allocation to port
// 0, is simply replayed on port 0.
//
// With NSP = 1 store addresses have a third pipeline, port SP: address, translation, protection,
// order check.  It never reads the cache.  Without it SP is port 0.  With one load port (NLP = 1)
// there is only port 0.
//
// Loads execute speculatively ahead of older stores.  A store that finds a younger load that
// already consumed stale data marks it for replay, and a predictor makes that load wait for this
// store next time: it knows the distance between the two, counted in stores (DEP_N).
//
// A load that cannot finish in the pipeline waits in the load queue, for a translation, a cache
// line, a free miss entry, or the address or the data of an older store, and is started again from
// there.  The address and the data of a store come independently of each other.  A load that waits
// for them is started shortly before they are there and meets them in the pipeline (FWD_EARLY); the
// last chance is M3, one cycle before the data are in the store queue.  A load that looks like it
// matches a store, but goes to another page, passes this store (FWD_SKIP).  The store leaves the
// store queue after the commit, for the write buffer of the D-cache.
//
// Atomics, cbo.clean, cbo.flush, cbo.inval and loads from devices wait until they are the oldest
// instruction.  Stores to devices, fences and cbo.zero take effect after their commit, at the head
// of the store queue.  Page table entries for lv_mmu are read through port 0.  An arbiter gives the
// slots of port 0 to these internal operations or to the issue queue.
//
// Pointer masking changes only the check for a valid address, which leaves out the masked bits, and
// the address reported by an exception.  Nothing else looks at the upper bits of an address.
// ============================================================================
module lv_lsu
  import lv_pkg::*;
(
    input logic clk,
    /* verilator lint_off SYNCASYNCNET */  // also read by assertions
    input logic rst_n,
    /* verilator lint_on SYNCASYNCNET */
    input logic [PAW-1:0] dram_end,
    input kill_t kill,
    input vmctx_t dvm,
    input pmpe_t [PMP_N-1:0] pmp,
    // ---- dispatch
    output logic [DW-1:0] lq_rdy,
    sq_rdy,  // room for one, two ...
    output lqt_t [DW-1:0] dp_lq,
    output sqt_t [DW-1:0] dp_sq,
    output logic [DW-1:0] dp_dep,
    output logic [DW-1:0][SQ_W-1:0] dp_dlo,
    dp_dhi,
    input logic [DW-1:0] dp_lqv,
    dp_sqv,  // allocate
    input logic [DW-1:0] dp_ld,
    dp_st,  // slot holds a load / store (early)
    input logic [DW-1:0] dp_stay,  // slot is valid and does not go in this cycle; then no younger one goes
    input rob_t [DW-1:0] dp_rob,
    input fu_e [DW-1:0] dp_fu,
    input logic [DW-1:0][5:0] dp_op,
    input logic [DW-1:0] dp_w,
    input logic [DW-1:0] dp_rdv,
    dp_rdfp,
    input logic [DW-1:0][PRW-1:0] dp_pd,
    input ptag_t [DW-1:0] dp_dtag,  // store data source
    input logic [DW-1:0] dp_dwr,  // ... already in the register file
    input logic [DW-1:0] dp_dan,  // ... announced before this cycle
    input logic [DW-1:0][LDVW-1:0] dp_dal,  // unconfirmed loads behind this announcement
    input logic [DW-1:0][8:0] dp_hash,
    // ---- issue slot arbitration
    output logic [NMP-1:0] iq_stall,  // slot of port 0, or of the port of the stores, used internally
    output logic iq_ldblock,  // no array slot for loads
    input logic iq_ld,  // queue issues a load this cycle (any port)
    // ---- operation entering M1
    input logic [NMP-1:0] ag_v,
    input memp_t [NMP-1:0] ag,
    input rob_t [NMP-1:0] ag_rob,
    input logic [NMP-1:0][63:0] ag_base,
    input logic [NMP-1:0][LDVW-1:0] ag_ldv,
    input logic rr_sta,  // an address of a store enters M1 in the next cycle, if nothing stops it
    input logic [SQ_W-1:0] rr_sq,
    // ---- store data read port
    output ptag_t std_tag,
    input logic [63:0] std_data,
    input ptag_t [NWR-1:0] wr_tag,  // registers being written
    input logic [NWR-1:0] wr_v,
    input wake_t [NWK-1:0] wkq,  // registers announced in the last cycle
    // ---- results
    output wake_t [NLP-1:0] wk,
    output logic [NLP-1:0] cancel,
    output logic [NLP-1:0] cancel_n,  // the same one cycle earlier, for copies of the register
    output logic [NLP-1:0] r3_v,  // M3 results for the bypass network (kills and misses ignored)
    output logic [NLP-1:0] r3_ok,  // hit and not killed: may be written back
    output logic [NLP-1:0] r3_fp,
    output logic [NLP-1:0][PRW-1:0] r3_p,
    output logic [NLP-1:0][63:0] r3_data,
    output logic [NLP-1:0] cp_ld_v,
    output rob_t [NLP-1:0] cp_ld_rob,
    output logic cp_st_v,
    output rob_t cp_st_rob,
    output excrep_t ex,
    output logic rp_v,
    output rob_t rp_rob,
    // ---- commit
    input rob_t rob_head,
    input logic rob_head_v,
    input logic [DW-1:0] c_ld,
    c_st,
    // ---- serialisation
    input logic drain_req,
    output logic drained,
    output logic fen_wait,  // a committed fence waits for older stores
    input logic clean_req,
    output logic clean_done,
    input logic tlb_flush,
    // ---- MMU
    output logic mm_req,
    output logic [26:0] mm_vpn,
    output logic mm_st,
    input logic mm_ack,
    input logic mm_done,
    input logic mm_flt,
    input logic [4:0] mm_cause,
    input logic mm_fill,
    input tlbe_t mm_ent,
    input logic pt_req,
    input logic [PAW-1:0] pt_pa,
    output logic pt_rsp,
    output logic [63:0] pt_data,
    output logic pt_err,
    // ---- AXI: cache lines
    output logic ar_valid,
    input logic ar_ready,
    output logic [PAW-1:0] ar_addr,
    output logic [MSW-1:0] ar_id,
    input logic r_valid,
    input logic [MSW-1:0] r_id,
    input logic [127:0] r_data,
    input logic r_err,
    input logic r_last,
    output logic aw_valid,
    input logic aw_ready,
    output logic [PAW-1:0] aw_addr,
    output logic [EVW-1:0] aw_id,
    output logic w_valid,
    input logic w_ready,
    output logic [127:0] w_data,
    output logic w_last,
    input logic b_valid,
    input logic [EVW-1:0] b_id,
    // ---- uncached accesses
    output logic uc_req,
    output logic uc_we,
    output logic [PAW-1:0] uc_addr,
    output logic [1:0] uc_size,
    output logic [63:0] uc_wdata,
    output logic [7:0] uc_wstrb,
    input logic uc_ack,
    input logic uc_rsp,
    input logic [63:0] uc_rdata,
    input logic uc_err,
    output logic ev_dcmiss,
    output logic [2:0] ev_st,  // instructions committed that write to the memory
    output ev_ls_t ev_ls,
    output ev_dc_t ev_dc,
    // ---- committed cacheable stores (simulation)
    output logic tr_st_v,
    output logic [PAW-1:0] tr_st_pa,
    output logic [7:0] tr_st_mask,
    output logic [63:0] tr_st_data,
    // ---- SRAM macros
    output dc_tag_req_t [NLP-1:0] dc_tag_req,
    input dc_tag_rd_t [NLP-1:0] dc_tag_rd,
    output dc_dat_req_t [NLP-1:0] dc_dat_req,
    input dc_dat_rd_t [NLP-1:0] dc_dat_rd
);
  // ================================================================= helpers
  function automatic logic [7:0] bmask(input logic [1:0] sz, input logic [2:0] a);
    case (sz)
      2'd0:    return 8'h01 << a;
      2'd1:    return 8'h03 << a;
      2'd2:    return 8'h0f << a;
      default: return 8'hff;
    endcase
  endfunction
  function automatic logic misal(input logic [1:0] sz, input logic [2:0] a);
    case (sz)
      2'd0:    return 1'b0;
      2'd1:    return a[0];
      2'd2:    return |a[1:0];
      default: return |a[2:0];
    endcase
  endfunction
  function automatic logic [SQ_N-1:0] thm(input logic [SQ_W-1:0] x);
    for (int i = 0; i < SQ_N; i++) thm[i] = (SQ_W'(i) < x);
  endfunction
  function automatic logic [LQ_N-1:0] thml(input logic [LQ_W-1:0] x);
    for (int i = 0; i < LQ_N; i++) thml[i] = (LQ_W'(i) < x);
  endfunction

  // Pointer masking, pm: see pmm_fit.  A virtual address has copies of bit 38 above it, a physical one zeros from bit 40 on.
  // va_bad: x has the address bits 63:39 that differ from that; those that are masked do not matter.
  function automatic logic va_bad(input logic [24:0] x, input logic [1:0] pm);
    return (|x[8:0]) | (~pm[0] & (|x[17:9])) | (~pm[1] & (|x[24:18]));
  endfunction
  // The address after masking: copies of the highest bit that is left, or zeros without translation
  function automatic logic [63:0] va_fit(input logic [63:0] a, input logic [1:0] pm,
                                         input logic vm);
    logic s;
    s = vm & (pm[0] ? a[47] : a[56]);
    return {pm[1] ? {7{s}} : a[63:57], pm[0] ? {9{s}} : a[56:48], a[47:0]};
  endfunction

  typedef enum logic [2:0] {
    K_LD,
    K_STA,
    K_PTW,
    K_AMO,
    K_INJ
  } kind_e;
  typedef struct packed {
    logic            v;
    kind_e           k;
    rob_t            rob;
    logic [LQ_W-1:0] lq;
    sqt_t            sq;
    logic [2:0]      op;            // funct3 style size/sign
    logic            amo;           // K_STA on behalf of AMO/SC
    logic            lr;            // K_STA for LR or CBO: only reads
    logic            cbo;           // K_STA for CBO: faults like a store; with amo: cbo.zero
    logic            sc;            // K_INJ carrying an SC result
    logic            rdv,    rdfp;
    logic [PRW-1:0]  pd;
    logic            dep;
    logic            wa;            // has waited for the address of a store
    logic [SQ_W-1:0] dlo,    dhi;
    logic            sk;            // passes the store skt, which goes to another page
    logic [SQ_W-1:0] skt;
    logic [63:0]     va;
    logic [63:0]     inj;
    logic            injerr;
  } mop_t;
  // A store address?  With a port of their own nothing else is there, and none is on another port.
  function automatic logic is_sta(input int unsigned p, input mop_t m);
    return (NSP != 0) ? (p == SP) : (m.k == K_STA);
  endfunction
  // Physical operations (page walks, atomics, injections) belong to the oldest
  // instruction or to no instruction at all and are never killed.
  function automatic logic dead(input kill_t kl, input mop_t m);
    return (m.k == K_LD || m.k == K_STA) & is_killed(kl, m.rob);
  endfunction

  // ============================================================== load queue
  typedef enum logic [3:0] {
    LS_IDLE,
    LS_PIPE,
    LS_DONE,
    LS_TLB,
    LS_MSHR,
    LS_SQ,
    LS_STA,
    LS_MFULL,
    LS_RDY,
    LS_HEAD,
    LS_UC
  } ls_e;
  logic [LQ_N-1:0] lq_v, lq_exec, lq_fwv, lq_cov, lq_rdv, lq_fp, lq_dep, lq_wa, lq_sk;
  ls_e            lq_st  [0:LQ_N-1];
  rob_t           lq_rob [0:LQ_N-1];
  logic [    2:0] lq_op  [0:LQ_N-1];
  logic [PRW-1:0] lq_pd  [0:LQ_N-1];
  sqt_t           lq_sq  [0:LQ_N-1];
  sqt_t           lq_wsq [0:LQ_N-1];  // store waited for; with lq_sk the store that is passed
  sqt_t           lq_fwt [0:LQ_N-1];  // store forwarded from
  logic [    8:0] lq_hash[0:LQ_N-1];
  logic [   63:0] lq_va  [0:LQ_N-1];  // all bits: a replay must see an invalid address again
  logic [PAW-1:0] lq_pa  [0:LQ_N-1];
  logic [MSW-1:0] lq_id  [0:LQ_N-1];
  lqt_t lhd, ltl;
  logic [LQ_N-1:0][SQ_W-1:0] lq_dlo, lq_dhi;  // distances for the predictor, as in memp_t

  // ============================================================= store queue
  logic [SQ_N-1:0]
      sq_v,
      sq_cm,
      sq_lo,
      sq_pok,
      sq_dok,
      sq_dwr,
      sq_unc,
      sq_amo,
      sq_lr,
      sq_cbo,
      sq_fen,
      sq_tw,
      sq_tr,
      sq_rep,
      sq_perf,
      sq_wr;  // wrap bit of the entry's sqt_t
  rob_t             sq_rob [0:SQ_N-1];
  logic  [     4:0] sq_aop [0:SQ_N-1];
  logic  [     1:0] sq_sz  [0:SQ_N-1];
  logic  [SQ_N-1:0] sq_rdv;
  logic  [ PRW-1:0] sq_pd  [0:SQ_N-1];
  ptag_t            sq_dtag[0:SQ_N-1];
  logic  [ VAW-1:0] sq_va  [0:SQ_N-1];
  logic  [     7:0] sq_msk [0:SQ_N-1];
  logic  [PAW-1:12] sq_pa  [0:SQ_N-1];
  logic  [    63:0] sq_dat [0:SQ_N-1];
  sqt_t shd, scm, stl;
  logic [SQ_W-1:0] sh;
  assign sh = shd[SQ_W-1:0];

  logic [LQ_W:0] lcnt;
  logic [SQ_W:0] scnt;
  assign lcnt = ltl - lhd;
  assign scnt = stl - shd;
  // Registered: entries allocated in this cycle count, entries freed in it do not.
  // Which slots go is late.  So everything is prepared for each slot that could be the first to stay: the number of loads and
  // stores before it, the tail and the room behind it.  The fewer go, the more room is left: an OR is enough to select it.
  logic [DW:0][DW:0] lbf, sbf;  // [s]: loads / stores before slot s, one-hot; [DW]: all slots go
  lqt_t [DW:0] ltn;
  sqt_t [DW:0] stn;  // tail if slot s is the first to stay
  always_comb begin
    logic [DW:0] lo, so;
    lqt_t x;
    sqt_t y;
    lo = (DW + 1)'(1);
    so = (DW + 1)'(1);
    x  = ltl;
    y  = stl;
    for (int s = 0; s <= DW; s++) begin
      lbf[s] = lo;
      sbf[s] = so;
      ltn[s] = x;
      stn[s] = y;
      if (s < DW) begin
        lo = dp_ld[s] ? lo << 1 : lo;
        so = dp_st[s] ? so << 1 : so;
        x  = x + (LQ_W + 1)'(dp_ld[s]);
        y  = y + (SQ_W + 1)'(dp_st[s]);
      end
    end
  end
  assign dp_lq = ltn[DW-1:0];
  assign dp_sq = stn[DW-1:0];
  lqt_t ltg;
  sqt_t stg;  // tail after this cycle
  always_comb begin
    logic f;
    f   = 1'b0;
    ltg = '0;
    stg = '0;
    for (int s = 0; s < DW; s++) begin
      ltg |= {(LQ_W + 1) {dp_stay[s] & ~f}} & ltn[s];
      stg |= {(SQ_W + 1) {dp_stay[s] & ~f}} & stn[s];
      f |= dp_stay[s];
    end
    ltg |= {(LQ_W + 1) {~f}} & ltn[DW];
    stg |= {(SQ_W + 1) {~f}} & stn[DW];
  end
  // The slots write their entries whether they go or not, as long as there is room, as in lv_rob: the entries behind the tail are
  // free, nobody reads them, and the slot that goes writes the same place again.  Only the valid bits need the late decision.
  logic [DW-1:0] dp_lw, dp_sw;
  for (genvar s = 0; s < DW; s++) begin : g_dpw
    assign dp_lw[s] = dp_ld[s] & (|(lbf[s][DW-1:0] & lq_rdy));
    assign dp_sw[s] = dp_st[s] & (|(sbf[s][DW-1:0] & sq_rdy));
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      lq_rdy <= '1;
      sq_rdy <= '1;
    end else
      for (int n = 0; n < DW; n++) begin
        logic [DW:0] x, y;  // room if slot s is the first to stay
        x = '0;
        y = '0;
        for (int s = 0; s <= DW; s++)
        for (int k = 0; k <= s; k++) begin
          x[s] |= lbf[s][k] & (lcnt <= (LQ_W + 1)'(LQ_N - 1 - n - k));
          y[s] |= sbf[s][k] & (scnt <= (SQ_W + 1)'(SQ_N - 1 - n - k));
        end
        lq_rdy[n] <= |(x &{1'b1, dp_stay});
        sq_rdy[n] <= |(y &{1'b1, dp_stay});
      end

  // =========================================================== pipe registers
  mop_t [NMP-1:0]
      is_op, q_op, p0, m1b;  // internal operations on their way to M1, only of ports 0 and SP
  mop_t [NMP-1:0] m1, m2, m3, m4;
  logic [NMP-1:0] m1_alive;

  // ------------------------------------------------ cache instance interface
  logic arr_gnt, arr_urgent, arr_urg_n, mq_v, mq_full, enq_v, enq_rdy, wb_empty, wb_drain;
  logic [NLP-1:0] dc_m3_hit, dc_m3_err;
  logic [  NLP-1:0][63:0] dc_m3_data;
  logic [     63:0]       enq_data;
  logic [  MSW-1:0]       mq_id;
  logic [NMSHR-1:0]       ms_v;
  logic [NMSHR-1:0][ 3:0] ms_beat;
  logic [  PAW-1:3]       enq_pa;
  logic [      7:0]       enq_mask;

  // ==================================================== issue slot arbitration
  // candidates: AMO engine, page walk, TLB-missed stores (on the port of the stores), load replays, inject
  logic am_req, pt_go, sr_v, rp_ok, inj_req, inj_gnt, am_gnt, pt_gnt, sr_gnt, rpl_gnt;
  mop_t am_op, pt_op, sr_op, rpl_op, inj_op;
  logic rpl_v;
  logic arr_used;
  // The winner is chosen in the cycle before its slot and registered, so the
  // issue queue sees a stall and a load block that come from flip-flops.
  logic [NMP-1:0] is_v, is_s, q_slot;
  logic q_arr;
  logic q_rv;  // FWD_EARLY: a replay has the slot; its operation is read in the cycle after the grant
  mop_t [NMP-1:0] q_opx;
  // The late arr_urg_n only decides whether the first in line may go, not who is first.
  // After 15 replays in a row the issue queue gets a slot: a store that the replayed
  // loads wait for may still be in it.
  logic s_am, s_pt, s_inj, s_sr, s_rpl, rpl_ok;  // rpl_ok: a replay gets the slot if there is one
  logic [3:0] rpl_n;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) rpl_n <= '0;
    else rpl_n <= rpl_gnt ? rpl_n + 1'b1 : '0;
  assign s_am    = am_req;
  assign s_pt    = pt_go   & ~am_req;
  assign s_inj   = inj_req & ~am_req & ~pt_go;
  assign s_sr    = sr_v    & ((NSP != 0) | (~am_req & ~pt_go & ~inj_req));
  assign s_rpl   = rpl_v   & ~am_req & ~pt_go & ~inj_req & ((NSP != 0) | ~sr_v);
  assign am_gnt  = s_am  & ~arr_urg_n;
  assign pt_gnt  = s_pt  & ~arr_urg_n;
  assign inj_gnt = s_inj;
  assign sr_gnt  = s_sr;
  assign rpl_ok  = ~am_req & ~pt_go & ~inj_req & ((NSP != 0) | ~sr_v) & ~arr_urg_n & ~(&rpl_n);
  assign rpl_gnt = rpl_v & rpl_ok;
  assign iq_stall   = q_slot;
  assign iq_ldblock = arr_urgent;
  assign arr_used   = q_arr | iq_ld;
  assign arr_gnt    = ~arr_used;
  always_comb begin
    is_op = '0;
    is_v = '0;
    is_op[0] = ({$bits(mop_t) {s_am}} & am_op) | ({$bits(mop_t) {s_pt}} & pt_op) |
        ({$bits(mop_t) {s_inj}} & inj_op) | ({$bits(mop_t) {s_rpl & ~FWD_EARLY}} & rpl_op);
    is_op[SP] |= {$bits(mop_t) {s_sr}} & sr_op;
    is_v[0] = am_gnt | pt_gnt | inj_gnt | (rpl_gnt & ~FWD_EARLY);
    is_v[SP] |= sr_gnt;
    for (int p = 0; p < NMP; p++) is_op[p].v = is_v[p] & ~dead(kill, is_op[p]);
    is_s = is_v;
    is_s[0] |= rpl_gnt;
    q_opx = q_op;
    if (FWD_EARLY) q_opx[0] |= {$bits(mop_t) {q_rv}} & rpl_op;  // q_op[0] is empty then
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      q_op <= '0;
      q_slot <= '0;
      q_arr <= 1'b0;
      p0 <= '0;
      m1b <= '0;
    end else begin
      q_op <= is_op;
      q_slot <= is_s;
      q_arr <= am_gnt | pt_gnt | rpl_gnt;
      p0 <= q_opx;
      m1b <= p0;
      for (int p = 0; p < NMP; p++) begin
        if (dead(kill, q_opx[p])) p0[p].v <= 1'b0;
        if (dead(kill, p0[p])) m1b[p].v <= 1'b0;
      end
    end

  // ======================================================================= M1
  logic [NMP-1:0] m1_cn;  // base register is being cancelled
  logic [NLP-1:0] m1_isld;
  logic [NLP-1:0] m3_ok;
  always_comb begin
    for (int p = 0; p < NMP; p++) begin
      m1[p] = m1b[p];
      if (ag_v[p]) begin
        m1[p]      = '0;
        m1[p].v    = 1'b1;
        m1[p].k    = K_LD;
        m1[p].rob  = ag_rob[p];
        m1[p].lq   = ag[p].lq[LQ_W-1:0];
        m1[p].sq   = ag[p].sq;
        m1[p].op   = ag[p].op[2:0];
        m1[p].rdv  = ag[p].rd_v;
        m1[p].rdfp = ag[p].rd_fp;
        m1[p].pd   = ag[p].pd;
        m1[p].dep  = ag[p].dep;
        m1[p].dlo  = ag[p].dlo;
        m1[p].dhi  = ag[p].dhi;
        m1[p].va   = ag_base[p] + {{52{ag[p].imm[11]}}, ag[p].imm};
        if (p == SP && (NSP != 0 || ag[p].fu != FU_LD)) m1[p].k = K_STA;
        if (p == SP && ag[p].fu == FU_AMO) begin
          m1[p].op  = {1'b0, 1'b1, ~ag[p].w};
          m1[p].cbo = is_cbo(ag[p].op[4:0]) | is_cbz(ag[p].op[4:0]);
          m1[p].lr  = (ag[p].op[4:0] == AMO_LR) | is_cbo(ag[p].op[4:0]);
          m1[p].amo = ~m1[p].lr;
        end
      end
      m1_cn[p] = ag_v[p] & ldv_hit(ag_ldv[p], cancel);
      m1_alive[p] = m1[p].v & ~dead(kill, m1[p]) & ~m1_cn[p];
    end
    for (int p = 0; p < NLP; p++) begin
      cancel_n[p] = m3[p].v & m3[p].rdv & ~m3_ok[p] & (m3[p].k == K_LD || m3[p].k == K_AMO || m3[p].k == K_INJ);
      m1_isld[p] = (m1[p].k == K_LD) | (m1[p].k == K_AMO) | (m1[p].k == K_INJ);
      wk[p] = '{
          v: m1[p].v & ~m1_cn[p] & m1_isld[p] & m1[p].rdv,
          tag: {m1[p].rdfp, m1[p].pd},
          ldv: ldv_new(p)
      };
    end
  end

  // ======================================================================= M2
  // Every change of the translation context flushes the pipeline, so one more register is not
  // visible to the instructions after it.
  vmctx_t vc;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) vc <= '0;
    else vc <= dvm;
  logic [NMP-1:0] dt_hit, m2_xl, m2_nc, m2_mis, m2_frh, m2_wr;
  logic [NMP-1:0] dt_nc, m3_un;  // the page must not be cached (Svpbmt)
  // Whether it is a store is decoded in M1: the access type is the first step of the longest path of M2, through the TLB to the tag
  // compare of the cache.  The TLB has its own copy of the register, because every entry reads it.
  logic [NMP-1:0] m1_wr, dt_wr;
  always_comb for (int p = 0; p < NMP; p++) m1_wr[p] = is_sta(p, m1[p]) & ~m1[p].lr;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) m2_wr <= '0;
    else m2_wr <= m1_wr;
  lv_dup #(
      .W(NMP)
  ) u_dtw (
      .clk,
      .rst_n,
      .d(m1_wr),
      .q(dt_wr)
  );
  logic [NMP-1:0][27:0] dt_ppn;
  logic [NMP-1:0]       dt_v;
  logic [NMP-1:0][26:0] dt_vpn;
  logic [NMP-1:0][ 1:0] dt_acc;
  logic fr_v, fr_st;
  logic [26:0] fr_vpn;
  logic [ 4:0] fr_cause;
  lv_tlb #(
      .N (DTLB_N),
      .NP(NMP)
  ) u_dtlb (
      .clk,
      .rst_n,
      .flush  (tlb_flush),
      .lk_v   (dt_v),
      .lk_vpn (dt_vpn),
      .lk_acc (dt_acc),
      .lk_prv (vc.prv),
      .lk_sum (vc.sum),
      .lk_mxr (vc.mxr),
      .lk_asid(vc.asid),
      .lk_hit (dt_hit),
      .lk_ppn (dt_ppn),
      .lk_nc  (dt_nc),
      .fill_v (mm_fill),
      .fill   (mm_ent)
  );
  always_comb
    for (int p = 0; p < NMP; p++) begin
      m2_xl[p] = vc.vm & (m2[p].k == K_LD || m2[p].k == K_STA);
      dt_v[p] = m2[p].v & m2_xl[p];
      dt_vpn[p] = m2[p].va[38:12];
      dt_acc[p] = dt_wr[p] ? ACC_W : ACC_R;
      m2_nc[p] = m2_xl[p] ? va_bad(m2[p].va[63:39] ^ {25{m2[p].va[38]}}, vc.pm) :
          va_bad({m2[p].va[63:PAW], 1'b0}, vc.pm);
      m2_mis[p] = (m2[p].k == K_LD || m2[p].k == K_STA) & ~m2[p].cbo &
          misal(m2[p].op[1:0], m2[p].va[2:0]);
      m2_frh[p] = fr_v & (fr_vpn == m2[p].va[38:12]) & (fr_st == m2_wr[p]);
    end

  // store queue search
  logic [NLP-1:0] sf_v, sf_blk, sf_cov, sf_unk;
  logic [NLP-1:0][SQ_W-1:0] sf_ix;
  logic [NLP-1:0][SQ_N-1:0]
      sf_oh, m2_tt;  // the match, one-hot; entries below the index of this operation
  logic [SQ_N-1:0] sq_cbz;  // cbo.zero: goes on like a store, complete with its address and done after its commit
  assign sq_cbz = sq_cbo & ~sq_lr;
  always_ff @(posedge clk) for (int p = 0; p < NLP; p++) m2_tt[p] <= thm(m1[p].sq[SQ_W-1:0]);
  // The data of a store on their way into the queue (see "store data capture"): their register is read now (se), they are written now
  // (sd).  FWD_EARLY: a load that is in M3 while they are written takes them from there; everything it needs to select them is found in M2.
  logic se_v, sd_v;
  logic [SQ_W-1:0] se_x, sd_ix;
  logic [63:0] sd_d;  // copied to all places of their size, as in the queue
  logic [SQ_N-1:0] se_oh, sd_oh;
  always_comb for (int i = 0; i < SQ_N; i++) se_oh[i] = FWD_EARLY & se_v & (se_x == SQ_W'(i));
  always_ff @(posedge clk) sd_oh <= se_oh;
  logic [NLP-1:0][SQ_N-1:0] m3_sfq;  // as m3_sfo, without the store whose data are not in the queue yet
  logic [NLP-1:0] m3_sfs;  // it is this one
  // Stores whose address the predictor wants to know: older than the first and not older than the last of these two tags, which
  // are prepared in M1.  All of them are older than the load as well, so the load never waits for a younger store.
  logic [NLP-1:0][SQ_N-1:0] m2_ta, m2_tb;
  logic [NLP-1:0] m2_wa, m2_wb;
  logic [NLP-1:0][SQ_N-1:0] sf_uo;  // the youngest one without address, one-hot
  always_ff @(posedge clk)
    for (int p = 0; p < NLP; p++) begin
      sqt_t a, b;
      a = m1[p].sq - {1'b0, m1[p].dlo};
      b = m1[p].sq - {1'b0, m1[p].dhi} - 1'b1;
      m2_ta[p] <= thm(a[SQ_W-1:0]);
      m2_wa[p] <= a[SQ_W];
      m2_tb[p] <= thm(b[SQ_W-1:0]);
      m2_wb[p] <= b[SQ_W];
    end
  // The store that a load passes: its page has been compared with that of the load, which is done again in M3.  Only port 0 has replays.
  logic [SQ_N-1:0] m2_sk;
  always_ff @(posedge clk)
    for (int i = 0; i < SQ_N; i++)
      m2_sk[i] <= FWD_SKIP & m1[0].sk & (m1[0].skt == SQ_W'(i));
  always_comb
    for (int p = 0; p < NLP; p++) begin
      logic [SQ_N-1:0] tt, c_old, c_hit, c_blk, c_unk, c_any, c_lo, c_cov, o_lo, o_hi, u_lo, u_hi;
      logic [7:0] msk;
      msk = bmask(m2[p].op[1:0], m2[p].va[2:0]);
      tt  = m2_tt[p];
      // older entries: below on the same lap, not below on the lap before (none is further away)
      for (int i = 0; i < SQ_N; i++) c_old[i] = tt[i] ^ sq_wr[i] ^ m2[p].sq[SQ_W];
      if (m2[p].k == K_PTW) c_old = sq_cm;
      for (int i = 0; i < SQ_N; i++) begin
        c_blk[i] = sq_v[i] & c_old[i] & (((sq_amo[i] | sq_fen[i]) & (m2[p].k == K_LD)) | (sq_cbz[i] & (m2[p].k == K_PTW)));
        c_hit[i] = sq_v[i] & c_old[i] & ~sq_amo[i] & ~sq_fen[i] & sq_lo[i] &
                   (sq_va[i][11:3] == m2[p].va[11:3]) & (|(sq_msk[i] & msk)) & ~(m2_sk[i] & (p == 0));
        c_unk[i] = sq_v[i] & c_old[i] & ~sq_amo[i] & ~sq_fen[i] & ~sq_lo[i];
        if (DEP_ON)
          c_unk[i] &= (m2_ta[p][i] ^ sq_wr[i] ^ m2_wa[p]) & ~(m2_tb[p][i] ^ sq_wr[i] ^ m2_wb[p]);
      end
      c_any   = c_blk | c_hit;
      c_lo    = c_any & tt;  // younger part of a wrapped window
      sf_v[p] = |c_any;
      for (int i = 0; i < SQ_N; i++) begin
        c_cov[i] = ((msk & ~sq_msk[i]) == 8'd0);
        o_lo[i]  = c_lo[i];
        o_hi[i]  = c_any[i];
        u_lo[i]  = c_unk[i] & tt[i];
        u_hi[i]  = c_unk[i];
        for (int j = i + 1; j < SQ_N; j++) begin
          o_lo[i] &= ~c_lo[j];
          o_hi[i] &= ~c_any[j];
          u_lo[i] &= ~(c_unk[j] & tt[j]);
          u_hi[i] &= ~c_unk[j];
        end
      end
      sf_uo[p] = (|(c_unk & tt)) ? u_lo : u_hi;
      sf_oh[p] = (|c_lo) ? o_lo : o_hi;
      sf_ix[p] = '0;
      for (int i = 0; i < SQ_N; i++) sf_ix[p] |= {SQ_W{sf_oh[p][i]}} & SQ_W'(i);
      sf_blk[p] = |(sf_oh[p] & c_blk);
      sf_cov[p] = |(sf_oh[p] & c_cov);
      sf_unk[p] = |c_unk;
    end

  // ================================================================= M2 -> M3
  logic [NMP-1:0] m3_tm, m3_xc;
  logic [NLP-1:0] m3_sfv, m3_sfb, m3_sfc, m3_unk;
  logic [NMP-1:0][4:0] m3_cause;
  logic [NMP-1:0][PAW-1:0] m2_pa, m3_pa;
  logic [NLP-1:0][SQ_N-1:0] m3_sfo;
  logic [NLP-1:0]           m3_sfd;  // load data come from the store queue
  sqt_t [NLP-1:0]           m3_sft;  // the store that matches
  // the store whose address the predictor wants to know
  logic [NLP-1:0][SQ_N-1:0] m3_uo;
  sqt_t [NLP-1:0]           m3_ut;
  // page of the store that the load of port 0 passes
  logic [PAW-1:12] m2_spa, m3_spa;
  always_comb begin
    m2_spa = '0;
    for (int i = 0; i < SQ_N; i++) m2_spa |= {(PAW - 12) {m2_sk[i]}} & sq_pa[i];
  end
  always_ff @(posedge clk) m3_spa <= m2_spa;
  always_comb
    for (int p = 0; p < NMP; p++)
      m2_pa[p] = m2_xl[p] ? {dt_ppn[p], m2[p].va[11:0]} : m2[p].va[PAW-1:0];
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m2 <= '0;
      m3 <= '0;
      m3_tm <= '0;
      m3_xc <= '0;
      m3_sfv <= '0;
      m3_sfb <= '0;
      m3_sfc <= '0;
      m3_unk <= '0;
      m3_uo <= '0;
      m3_cause <= '0;
      m3_pa <= '0;
      m3_un <= '0;
      m3_sfo <= '0;
      m3_sfq <= '0;
      m3_sfs <= '0;
      m3_sfd <= '0;
      m3_sft <= '0;
    end else begin
      m2 <= m1;
      m3 <= m2;
      m3_pa <= m2_pa;
      m3_sfv <= sf_v;
      m3_sfb <= sf_blk;
      m3_sfc <= sf_cov;
      m3_sfo <= sf_oh;
      for (int p = 0; p < NLP; p++) begin
        m3_sfq[p] <= sf_oh[p] & ~se_oh;
        m3_sfs[p] <= |(sf_oh[p] & se_oh);
      end
      m3_unk <= sf_unk;
      m3_uo  <= sf_uo;
      for (int p = 0; p < NMP; p++) begin
        m2[p].v <= m1_alive[p];
        m3[p].v <= m2[p].v & ~dead(kill, m2[p]);
        m3_un[p] <= m2_xl[p] & dt_nc[p];
        m3_tm[p] <= m2_xl[p] & ~dt_hit[p] & ~m2_nc[p] & ~m2_mis[p] & ~m2_frh[p];
        m3_xc[p]  <= (m2[p].k == K_LD || m2[p].k == K_STA) & (m2_mis[p] | m2_nc[p] | (m2_xl[p] & ~dt_hit[p] & m2_frh[p]));
        if (m2_wr[p])
          m3_cause[p] <= m2_mis[p] ? EXC_SADDR : m2_nc[p] ? (m2_xl[p] ? EXC_SPAGE : EXC_SACCESS) : fr_cause;
        else
          m3_cause[p] <= (m2_mis[p] ? EXC_LADDR : m2_nc[p] ? (m2_xl[p] ? EXC_LPAGE : EXC_LACCESS) : fr_cause)
                       | {3'd0, m2[p].cbo, 1'b0};  // the cause of a store is that of a load plus 2
      end
      for (int p = 0; p < NLP; p++) begin
        m3_sfd[p] <= sf_v[p] & (m2[p].k == K_LD);
        m3_sft[p] <= {|(sf_oh[p] & sq_wr), sf_ix[p]};
      end
    end
  end

  // ======================================================================= M3
  logic [NLP-1:0] m3_pgm;  // the matching store is known to go to another page
  logic [NLP-1:0] m3_skx;  // the store that the load has passed is on the same page
  logic [NMP-1:0] m3_ca, m3_io, m3_pmx, m3_alive;
  logic [NLP-1:0] m3_fwd, m3_cfl, m3_dep;
  logic [NLP-1:0][63:0] m3_dw, m3_res;
  // Physical memory protection.  Page table reads count as reads of supervisor mode, whatever the mode is by now.
  // A load that is not allowed counts as a miss, so nothing ever works with its data.
  logic [NMP-1:0] m3_deny, m3_st;
  for (genvar p = 0; p < NMP; p++) begin : g_pmp
    assign m3_st[p] = is_sta(p, m3[p]) & ~m3[p].lr;
    lv_pmp u_pmp (
        .pmp,
        .ppn (m3_pa[p][PAW-1:12]),
        .m   ((vc.prv == PRV_M) & (m3[p].k != K_PTW)),
        .x   (1'b0),
        .r   (~m3_st[p]),
        .w   (m3_st[p]),
        .deny(m3_deny[p])
    );
  end
  always_comb
    for (int p = 0; p < NMP; p++) begin
      logic mem;
      // Memory that must not be cached is accessed like a device: by the oldest instruction, in the order of the program.  There
      // are no atomic operations on it, but the ones on the line of a cache, for which another page may have it, and cbo.zero.
      mem = pa_cacheable(m3_pa[p], dram_end);
      m3_ca[p] = mem & ~m3_un[p];
      m3_io[p] = pa_io(m3_pa[p]) | (mem & m3_un[p]);
      m3_alive[p] = m3[p].v & ~dead(kill, m3[p]);
      m3_pmx[p] = (m3[p].k == K_LD || m3[p].k == K_STA) &
          (m3_deny[p] | (~mem & (~pa_io(m3_pa[p]) | m3[p].amo | (m3[p].lr & ~m3[p].cbo))) |
           (mem & m3_un[p] & (m3[p].amo | m3[p].lr) & ~m3[p].cbo));
    end
  always_comb
    for (int p = 0; p < NLP; p++) begin
      logic [63:0] fw_d, sh64;
      logic [PAW-1:12] fw_pa;
      fw_pa = '0;
      fw_d  = '0;
      for (int i = 0; i < SQ_N; i++) begin
        fw_pa |= {(PAW - 12) {m3_sfo[p][i]}} & sq_pa[i];
        fw_d |= {64{m3_sfq[p][i]}} & sq_dat[i];
      end
      fw_d |= {64{m3_sfs[p]}} & sd_d;
      m3_fwd[p] = m3_sfd[p] & ~m3_sfb[p] & m3_sfc[p] & (|(m3_sfo[p] & (sq_dok | sd_oh) & sq_pok & ~sq_unc)) & (fw_pa == m3_pa[p][PAW-1:12]);
      m3_pgm[p] = (|(m3_sfo[p] & sq_pok)) & (fw_pa != m3_pa[p][PAW-1:12]);
      m3_cfl[p] = m3_sfv[p] & ~m3_fwd[p];
      m3_dep[p] = m3[p].dep & m3_unk[p];
      m3_skx[p] = (p == 0) & FWD_SKIP & m3[p].sk & (m3_spa == m3_pa[p][PAW-1:12]);
      case (m3[p].k)
        K_LD:
        m3_ok[p] = ~m3_xc[p] & ~m3_tm[p] & m3_ca[p] & ~m3_deny[p] & ~m3_cfl[p] & ~m3_dep[p] & ~m3_skx[p] & (m3_fwd[p] | (dc_m3_hit[p] & ~dc_m3_err[p]));
        K_AMO: m3_ok[p] = dc_m3_hit[p] & ~dc_m3_err[p];
        K_PTW:
        m3_ok[p] = (dc_m3_hit[p] & ~m3_sfv[p]) | m3_deny[p];  // answered with an error (m4_err)
        K_INJ: m3_ok[p] = ~m3[p].injerr;
        default: m3_ok[p] = 1'b0;
      endcase
      m3_dw[p] = (m3[p].k == K_INJ) ? m3[p].inj : m3_sfd[p] ? fw_d : dc_m3_data[p];   // no cache data if a store matches
      sh64 = m3_dw[p] >> {m3[p].va[2:0], 3'b0};
      case (m3[p].op)
        3'd0:    m3_res[p] = {{56{sh64[7]}},  sh64[7:0]};
        3'd1:    m3_res[p] = {m3[p].rdfp ? 48'hffff_ffff_ffff : {48{sh64[15]}}, sh64[15:0]};
        3'd2:    m3_res[p] = {m3[p].rdfp ? 32'hffff_ffff : {32{sh64[31]}}, sh64[31:0]};
        3'd4:    m3_res[p] = {56'd0, sh64[7:0]};
        3'd5:    m3_res[p] = {48'd0, sh64[15:0]};
        3'd6:    m3_res[p] = {32'd0, sh64[31:0]};
        default: m3_res[p] = sh64;
      endcase
      r3_v[p]    = m3[p].v & m3[p].rdv & (m3[p].k != K_PTW);     // hit or not: after a miss the readers are cancelled
      r3_fp[p] = m3[p].rdfp;
      r3_p[p] = m3[p].pd;
      r3_data[p] = m3_res[p];
    end

  assign r3_ok = m3_alive[NLP-1:0] & m3_ok;
  always_comb
    for (int p = 0; p < NLP; p++) begin
      m3_ut[p] = {|(m3_uo[p] & sq_wr), SQ_W'(0)};
      for (int i = 0; i < SQ_N; i++) m3_ut[p][SQ_W-1:0] |= {SQ_W{m3_uo[p][i]}} & SQ_W'(i);
    end

  // ======================================================================= M4
  logic [NMP-1:0] m4_xc, m4_tm, m4_alive;
  logic [NLP-1:0] m4_ok, m4_io, m4_cfl, m4_dep, m4_miss, m4_fwd, m4_cov, m4_pgm, m4_skx;
  logic [NMP-1:0][    4:0] m4_cause;  // only ports 0 and SP
  logic [NMP-1:0][PAW-1:0] m4_pa;
  sqt_t [NLP-1:0]          m4_sft;
  sqt_t [NLP-1:0]          m4_ut;
  logic [   63:0]          m4_dw;  // port 0
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m4 <= '0;
      {m4_ok, m4_xc, m4_tm, m4_io, m4_cfl, m4_dep, m4_miss, m4_fwd, m4_cov, m4_pgm, m4_skx} <= '0;
      m4_cause <= '0;
      m4_pa <= '0;
      m4_sft <= '0;
      m4_ut <= '0;
      m4_dw <= '0;
      cancel <= '0;
    end else begin
      m4 <= m3;
      m4_ok <= m3_ok;
      m4_pa <= m3_pa;
      m4_dw <= m3_dw[0];
      m4_sft <= m3_sft;
      m4_ut <= m3_ut;
      m4_fwd <= m3_fwd;
      m4_cov <= m3_sfc & ~m3_sfb & ~m3_pgm;  // worth another try as soon as the store has its data
      m4_pgm <= ~m3_sfb & m3_pgm;
      m4_xc <= '0;
      m4_tm <= '0;
      m4_io <= '0;
      m4_cfl <= '0;
      m4_dep <= '0;
      m4_skx <= '0;
      m4_miss <= '0;
      for (int p = 0; p < NMP; p++) begin
        m4[p].v  <= m3_alive[p];
        m4[p].va <= va_fit(m3[p].va, vc.pm, vc.vm);  // for the report of an exception
        if (p == 0 || p == SP)
          m4_cause[p] <= m3_xc[p] ? m3_cause[p] : ((m3_pmx[p] & is_sta(
              p, m3[p]
          ) & (~m3[p].lr | m3[p].cbo)) | (m3[p].k == K_AMO & ~m3[p].lr)) ? EXC_SACCESS :
              EXC_LACCESS;
        if (m3_xc[p]) m4_xc[p] <= 1'b1;
        else if (m3_tm[p]) m4_tm[p] <= 1'b1;
        else if (m3_pmx[p]) m4_xc[p] <= 1'b1;
      end
      for (int p = 0; p < NLP; p++) begin
        cancel[p] <= cancel_n[p];
        if (!(m3_xc[p] | m3_tm[p] | m3_pmx[p])) begin
          if (m3[p].k == K_INJ) m4_xc[p] <= m3[p].injerr;
          else if (m3[p].k == K_LD && m3_io[p]) m4_io[p] <= 1'b1;
          else if ((m3[p].k == K_LD || m3[p].k == K_PTW) && m3_cfl[p]) m4_cfl[p] <= 1'b1;
          else if (m3[p].k == K_LD && m3_dep[p]) m4_dep[p] <= 1'b1;
          else if (m3[p].k == K_LD && m3_skx[p]) m4_skx[p] <= 1'b1;
          else if (((m3[p].k == K_LD && !m3_fwd[p]) || m3[p].k == K_AMO) && dc_m3_hit[p] && dc_m3_err[p])
            m4_xc[p] <= 1'b1;  // bus error
          else if (m3[p].k != K_STA && !m3_ok[p]) m4_miss[p] <= 1'b1;
        end
      end
    end
  end

  // one miss per cycle, port 0 first; a miss of port 1 to the same line shares it
  logic [NLP-1:0] mq_a;
  logic           m4_lost;  // port 1 has to try again
  logic ex_l, ex_s;  // exceptions of port 0 and of a port of the stores
  logic [PAW-1:0] mq_pa;
  logic [VAW-1:0] ex_a;  // address of an operation of port 0 that comes again with the physical one
  assign ex_a = (m4[0].k == K_INJ) ? lq_va[m4[0].lq][VAW-1:0] : sq_va[sh];
  always_comb begin
    for (int p = 0; p < NMP; p++) m4_alive[p] = m4[p].v & ~dead(kill, m4[p]);
    for (int p = 0; p < NLP; p++) begin
      mq_a[p]      = m4[p].v & m4_miss[p];
      cp_ld_v[p]   = m4_alive[p] & m4_ok[p] & ((m4[p].k == K_LD) | (m4[p].k == K_INJ & ~m4[p].sc));
      cp_ld_rob[p] = m4[p].rob;
    end
    mq_v     = |mq_a;
    mq_pa    = mq_a[0] ? m4_pa[0] : m4_pa[NLP-1];
    m4_lost  = mq_a[0] & mq_a[NLP-1] & (m4_pa[0][PAW-1:6] != m4_pa[NLP-1][PAW-1:6]);
    // Exceptions, one per cycle.  A store goes before a load of port 0, which is replayed.  The other operations of port 0
    // belong to the oldest instruction: its trap removes the store.
    ex_l     = m4_alive[0] & m4_xc[0] & (m4[0].k != K_PTW);
    ex_s     = (NSP != 0) & m4_alive[SP] & m4_xc[SP] & ~(ex_l & (m4[0].k != K_LD));
    ex.v     = ex_l | ex_s;
    ex.rob   = ex_s ? m4[SP].rob : m4[0].rob;
    ex.cause = ex_s ? m4_cause[SP] : m4_cause[0];
    ex.tval  = ex_s ? m4[SP].va : m4[0].va;
    // Errors of the bus: these addresses are valid, so after the masking their upper bits are copies of bit 39 or, without
    // translation, zeros.
    if (~ex_s & (m4[0].k == K_INJ || m4[0].k == K_AMO)) ex.tval = {{24{vc.vm & ex_a[VAW-1]}}, ex_a};
  end

  // ---------------------------------------------------- memory order violation
  logic [LQ_N-1:0] vio, viol, vio_o, vil_o, voh, m4_yng;
  logic       vv;
  logic [7:0] m4_msk;
  logic [8:0] v_hash;
  rob_t       v_rob;
  sqt_t       v_sq;
  sqt_t       fw_d   [0:LQ_N-1];
  // Age is compared in M3.  An entry that is allocated meanwhile has not executed in M4.
  always_ff @(posedge clk)
    for (int i = 0; i < LQ_N; i++)
      m4_yng[i] <= rob_younger(lq_rob[i], m3[SP].rob);
  always_comb begin
    m4_msk = bmask(m4[SP].op[1:0], m4[SP].va[2:0]);
    // A load that took its data from a store younger than this one is right.  The two
    // stores were in the queue together, so the sign of the distance tells their order;
    // the forwarding store may have left the queue since.
    for (int i = 0; i < LQ_N; i++) fw_d[i] = lq_fwt[i] - m4[SP].sq;
    for (int i = 0; i < LQ_N; i++)
    vio[i] = lq_v[i] & lq_exec[i] & m4_yng[i] & (lq_pa[i][PAW-1:3] == m4_pa[SP][PAW-1:3]) &
        (|(bmask(lq_op[i][1:0], lq_pa[i][2:0]) & m4_msk)) & ~(lq_fwv[i] & ~fw_d[i][SQ_W]);
    viol = vio & ~thml(lhd[LQ_W-1:0]);  // older part first
    vv = m4_alive[SP] & is_sta(SP, m4[SP]) & ~m4[SP].amo & ~m4[SP].lr & ~m4_xc[SP] & ~m4_tm[SP] &
        (|vio);
    for (int i = 0; i < LQ_N; i++) begin
      vio_o[i] = vio[i];
      vil_o[i] = viol[i];
      for (int j = 0; j < i; j++) begin
        vio_o[i] &= ~vio[j];
        vil_o[i] &= ~viol[j];
      end
    end
    voh    = (|viol) ? vil_o : vio_o;
    v_rob  = '0;
    v_hash = '0;
    v_sq   = '0;
    for (int i = 0; i < LQ_N; i++) begin
      v_sq |= {(SQ_W + 1) {voh[i]}} & lq_sq[i];
      v_rob |= {(ROB_W + 1) {voh[i]}} & lq_rob[i];
      v_hash |= {9{voh[i]}} & lq_hash[i];
    end
  end
  // ---- loads that have read too early.  Everything is forgotten from time to time, so that no load waits for ever without need.
  logic [16:0] dclr;
  logic [ 8:0] rp_hash;
  sqt_t rp_lsq, rp_ssq;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rp_v <= 1'b0;
      rp_rob <= '0;
      rp_hash <= '0;
      rp_lsq <= '0;
      rp_ssq <= '0;
      dclr <= '0;
    end else begin
      rp_v <= vv;
      rp_rob <= v_rob;
      rp_hash <= v_hash;
      rp_lsq <= v_sq;
      rp_ssq <= m4[SP].sq;
      dclr <= dclr + 1'b1;
    end
  if (DEP_ON) begin : g_dep
    // An entry has the distances from the load to the nearest and to the farthest store, counted in stores.  It is given up after
    // DEP_C loads in a row that have waited and then did not take their data from a store: all these waits together cost about as
    // much as one restart after a wrong load.
    // Two loads with the same place in the table share the entry: from then on it counts for all loads of this place and has the
    // distances of both.  If one threw the other out, both would read too early in every round of a loop.
    localparam int unsigned TW = (DEP_W < 9) ? 9 - DEP_W : 1;
    localparam logic [2:0] DEP_C = 3'd7;
    typedef struct packed {
      logic            mix;      // shared: the tag does not count
      logic [TW-1:0]   tag;
      logic [SQ_W-1:0] lo,  hi;
    } dep_t;
    logic [DEP_N-1:0][2:0] dc;  // 0: no entry
    dep_t dt[0:DEP_N-1];
    dep_t up, uo;  // entry to be written, and what it had
    logic up_v, uo_t, uo_v;  // uo_t: the place was taken, uo_v: by an entry for this load
    logic [2:0] uo_c;
    logic [DEP_W-1:0] up_ix;
    logic [SQ_W-1:0] rp_d;
    logic vn_v, vn_g, vu_v, vu_g;  // a load has waited, it was worth it
    // one update at a time: a load that has read too early goes first, then one that has waited (a replay, so on port 0)
    logic [8:0] vn_h, ur_h;
    logic [DEP_W-1:0] ur_ix;
    assign ur_h  = rp_v ? rp_hash : vn_h;
    assign ur_ix = ur_h[DEP_W-1:0];
    assign rp_d  = SQ_W'(rp_lsq - rp_ssq - 1'b1);
    function automatic logic [TW-1:0] tg(input logic [8:0] hs);
      return (DEP_W < 9) ? hs[8-:TW] : '0;
    endfunction
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        dc   <= '0;
        up_v <= 1'b0;
        uo_t <= 1'b0;
        uo_v <= 1'b0;
        uo_c <= '0;
        vn_v <= 1'b0;
        vn_g <= 1'b0;
        vu_v <= 1'b0;
        vu_g <= 1'b0;
      end else begin
        vn_v <= m4[0].v & (m4[0].k == K_LD) & m4[0].wa & (m4_ok[0] | (m4_cfl[0] & ~m4_pgm[0]));
        vn_g <= m4_fwd[0] | m4_cfl[0];
        up_v <= rp_v;
        vu_v <= vn_v & ~rp_v;
        vu_g <= vn_g;
        uo_t <= dc[ur_ix] != 3'd0;
        uo_v <= (dc[ur_ix] != 3'd0) & (dt[ur_ix].mix | (dt[ur_ix].tag == tg(ur_h)));
        uo_c <= dc[ur_ix];
        if (up_v) dc[up_ix] <= DEP_C;
        else if (vu_v & uo_v) dc[up_ix] <= vu_g ? DEP_C : uo_c - 3'd1;
        if (dclr == '0) dc <= '0;
      end
    always_ff @(posedge clk) begin
      vn_h  <= lq_hash[m4[0].lq];
      up_ix <= ur_ix;
      up    <= '{mix: 1'b0, tag: tg(rp_hash), lo: rp_d, hi: rp_d};
      uo    <= dt[ur_ix];
      if (up_v) begin
        dt[up_ix].mix <= uo_t & (uo.mix | (uo.tag != up.tag));
        dt[up_ix].tag <= up.tag;
        dt[up_ix].lo  <= (uo_t && uo.lo < up.lo) ? uo.lo : up.lo;
        dt[up_ix].hi  <= (uo_t && uo.hi > up.hi) ? uo.hi : up.hi;
      end
    end
    always_comb
      for (int s = 0; s < DW; s++) begin
        dep_t e;
        e = dt[dp_hash[s][DEP_W-1:0]];
        dp_dep[s] = (dc[dp_hash[s][DEP_W-1:0]] != 3'd0) & (e.mix | (e.tag == tg(dp_hash[s])));
        dp_dlo[s] = e.lo;
        dp_dhi[s] = e.hi;
      end
  end else begin : g_dtab
    logic [511:0] dtab;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) dtab <= '0;
      else begin
        if (dclr == '0) dtab <= '0;
        if (rp_v) dtab[rp_hash] <= 1'b1;
      end
    always_comb for (int s = 0; s < DW; s++) dp_dep[s] = dtab[dp_hash[s]];
    assign dp_dlo = '0;
    assign dp_dhi = '0;
  end

  // ================================================== load queue state machine
  // Stores whose address is known (sq_lkq), and without DEP_ON the oldest one with an unknown address (uk).  Both are one cycle
  // old, which is safe: a store that is known stays known, and new stores are younger than waiting loads.
  // FWD_EARLY: an address counts from the cycle on in which its operation reads the register; the load is in M2 five cycles later.
  // If that operation has to start again, the load finds no address and waits again.
  logic uk_v;
  sqt_t uk_t;
  logic [SQ_N-1:0] sq_lk, sq_lkq;
  always_comb begin
    sq_lk = sq_lo;
    if (FWD_EARLY) begin
      if (rr_sta) sq_lk[rr_sq] = 1'b1;
      if (ag_v[SP] & (ag[SP].fu != FU_LD)) sq_lk[ag[SP].sq[SQ_W-1:0]] = 1'b1;
    end
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) sq_lkq <= '0;
    else sq_lkq <= sq_lk;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      uk_v <= 1'b0;
      uk_t <= '0;
    end else begin
      logic [SQ_N-1:0] u, uo;
      u  = DEP_ON ? '0 : sq_v & ~sq_lk & ~sq_amo & ~sq_fen;
      uo = u & ~thm(sh);
      uk_v <= |u;
      for (int i = SQ_N - 1; i >= 0; i--) if ((|uo) ? uo[i] : u[i]) uk_t <= {sq_wr[i], SQ_W'(i)};
    end

  // Data of the stores that are there, or that will be when a load that starts in this cycle is in M3.
  //   cycle   0  the register with the data is announced     3  it is written; the store is picked (sq_aq)
  //           1  the wakeup is registered, match             4  the register is read for the store
  //           2  sq_an: the load starts                      5  the data are written into the queue; a load in M3 finds them
  //                                                          7  M3 of the load that has been started
  // Too early is no harm: the load finds no data and waits again.  The announcement counts until a load that it depends on
  // has no hit, as in an issue queue.
  logic [SQ_N-1:0] sq_an, sq_ann, sq_aq, sq_soon;
  logic [SQ_N-1:0][LDVW-1:0] sq_al, sq_aln;
  always_comb
    for (int i = 0; i < SQ_N; i++) begin
      logic            h;
      logic [LDVW-1:0] l;
      h = 1'b0;
      l = '0;
      for (int k = 0; k < NWK; k++)
      if (wkq[k].v && wkq[k].tag == sq_dtag[i]) begin
        h = 1'b1;
        l |= wkq[k].ldv;
      end
      if (!h) l = sq_al[i];
      sq_ann[i] = (h | sq_an[i]) & ~ldv_hit(l, cancel);
      sq_aln[i] = ldv_age(l);
    end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      sq_an <= '0;
      sq_aq <= '0;
      sq_al <= '0;
    end else if (FWD_EARLY) begin
      sq_an <= sq_ann;
      sq_al <= sq_aln;
      for (int i = 0; i < SQ_N; i++) sq_aq[i] <= sq_an[i] & ~ldv_hit(sq_al[i], cancel);
      for (int s = 0; s < DW; s++)
      if (dp_sw[s]) begin
        sq_an[dp_sq[s][SQ_W-1:0]] <= dp_dan[s];
        sq_al[dp_sq[s][SQ_W-1:0]] <= dp_dal[s];
        sq_aq[dp_sq[s][SQ_W-1:0]] <= 1'b0;
      end
    end
  assign sq_soon = FWD_EARLY ? sq_dwr | sq_an : sq_dok;

  logic [LQ_N-1:0]
      le, leo, le1, leo1, lpo;  // may start; the first of them; the one that starts, one-hot
  logic            lp_v;
  logic [LQ_W-1:0] lp_ix;
  always_comb begin
    for (int i = 0; i < LQ_N; i++) begin
      logic [SQ_W-1:0] ws;
      sqt_t            ud;
      ws = lq_wsq[i][SQ_W-1:0];
      ud = uk_t - lq_sq[i];  // negative: that store is older than the load
      case (lq_st[i])
        LS_RDY: le[i] = 1'b1;
        LS_MSHR: le[i] = ~ms_v[lq_id[i]] | ms_beat[lq_id[i]][lq_pa[i][5:4]];
        LS_SQ:
        le[i] = ~sq_v[ws] | (sq_wr[ws] ^ lq_wsq[i][SQ_W]) | (lq_cov[i] & sq_soon[ws] & sq_pok[ws] & ~sq_unc[ws]) | lq_sk[i];
        LS_STA:
        le[i] = DEP_ON ? ~sq_v[ws] | (sq_wr[ws] ^ lq_wsq[i][SQ_W]) | sq_lkq[ws] : ~uk_v | ~ud[SQ_W];
        LS_MFULL: le[i] = ~(&ms_v);
        default: le[i] = 1'b0;
      endcase
      le[i] = le[i] & lq_v[i] & ~is_killed(kill, lq_rob[i]);
    end
    leo  = le & ~thml(lhd[LQ_W-1:0]);
    lp_v = |le;
    for (int i = 0; i < LQ_N; i++) begin
      le1[i]  = le[i];
      leo1[i] = leo[i];
      for (int j = 0; j < i; j++) begin
        le1[i] &= ~le[j];
        leo1[i] &= ~leo[j];
      end
    end
    lpo   = (|leo) ? leo1 : le1;
    lp_ix = '0;
    for (int i = 0; i < LQ_N; i++) lp_ix |= {LQ_W{lpo[i]}} & LQ_W'(i);
  end
  // replay buffer: two loads, so that picking the next one does not wait for the grant.
  // A load that is killed in the cycle of its grant wastes the slot (see is_op).
  // FWD_EARLY: with an empty buffer the load that is chosen asks for the slot at once.
  logic rq_v, rs_v, rq_go, rs_ok, rq_kl;
  logic [LQ_W-1:0] rq_ix, rs_ix, q_ix, rpl_ix;
  logic lp_take;
  assign lp_take = lp_v & ~rs_v;
  assign rpl_v   = rq_v | (FWD_EARLY & lp_v);
  assign rq_kl   = is_killed(kill, lq_rob[rq_ix]);
  assign rq_go   = rpl_ok | rq_kl;  // only with rq_v; lp_v is late and stays out of it
  assign rs_ok   = rs_v & ~is_killed(kill, lq_rob[rs_ix]);
  assign rpl_ix  = FWD_EARLY ? q_ix : rq_ix;
  always_comb begin
    rpl_op      = '0;
    rpl_op.v    = 1'b1;
    rpl_op.k    = K_LD;
    rpl_op.rob  = lq_rob[rpl_ix];
    rpl_op.lq   = rpl_ix;
    rpl_op.sq   = lq_sq[rpl_ix];
    rpl_op.op   = lq_op[rpl_ix];
    rpl_op.rdv  = lq_rdv[rpl_ix];
    rpl_op.rdfp = lq_fp[rpl_ix];
    rpl_op.pd   = lq_pd[rpl_ix];
    rpl_op.dep  = lq_dep[rpl_ix];
    rpl_op.wa   = lq_wa[rpl_ix];
    rpl_op.dlo  = lq_dlo[rpl_ix];
    rpl_op.dhi  = lq_dhi[rpl_ix];
    rpl_op.sk   = lq_sk[rpl_ix];
    rpl_op.skt  = lq_wsq[rpl_ix][SQ_W-1:0];
    rpl_op.va   = lq_va[rpl_ix];
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rq_v  <= 1'b0;
      rs_v  <= 1'b0;
      rq_ix <= '0;
      rs_ix <= '0;
      q_rv  <= 1'b0;
      q_ix  <= '0;
    end else begin
      q_rv <= FWD_EARLY & rpl_gnt & ~(rq_v & rq_kl);
      q_ix <= rq_v ? rq_ix : lp_ix;
      if (rq_v & ~rq_go) begin
        rs_v <= rs_ok | lp_take;
        if (lp_take) rs_ix <= lp_ix;
      end else begin
        rq_v  <= rs_ok | (lp_take & ~(FWD_EARLY & ~rq_v & rpl_ok));
        rq_ix <= rs_v ? rs_ix : lp_ix;
        rs_v  <= 1'b0;
      end
    end

`ifndef SYNTHESIS
  // Loads that are somewhere between the choice and M4, and those that are there twice.
  logic [LQ_N-1:0] pip, pip2;
  always_comb begin
    pip  = '0;
    pip2 = '0;
    if (q_rv) pip[q_ix] = 1'b1;
    for (int p = 0; p < NLP; p++)
    for (int k = 0; k < 6; k++) begin
      mop_t x;
      case (k)
        0:       x = (p == 0) ? q_op[0] : '0;
        1:       x = (p == 0) ? p0[0] : '0;
        2:       x = m1[p];
        3:       x = m2[p];
        4:       x = m3[p];
        default: x = m4[p];
      endcase
      if (x.v && x.k == K_LD) begin
        pip2[x.lq] |= pip[x.lq];
        pip[x.lq] = 1'b1;
      end
    end
  end
  a_once :  // a load goes through the pipeline once at a time; only then the state in M4 is its own
  assert property (@(posedge clk) disable iff (!rst_n) (pip2 & lq_v) == '0)
  else $error("a load is twice in the pipeline: %h", pip2 & lq_v);
  a_rpl :  // the load that is chosen is nowhere else
  assert property (@(posedge clk) disable iff (!rst_n) lp_take |-> !pip[lp_ix] && !(rq_v && rq_ix == lp_ix))
  else $error("load %0d is started while it runs", lp_ix);
  a_rs :  // the second place of the replay buffer is only used behind the first
  assert property (@(posedge clk) disable iff (!rst_n) rs_v |-> rq_v)
  else $error("replay buffer: hole");
  a_qrv :  // a replay is alone in its slot
  assert property (@(posedge clk) disable iff (!rst_n) q_rv |-> FWD_EARLY && q_slot[0] && q_op[0] == '0 && (!lq_v[q_ix] || lq_st[q_ix] == LS_PIPE))
  else $error("the slot of a replay is not its own");
  for (genvar i = 0; i < SQ_N; i++) begin : g_an
    // A register is written at most three cycles after its announcement, unless that is taken back.  So a load that starts too early
    // does so only a few times.
    a_an :
    assert property (@(posedge clk) disable iff (!rst_n) (sq_v[i] && sq_an[i] && !sq_dwr[i]) [* 2] |=> !sq_v[i] || !sq_an[i] || sq_dwr[i])
    else $error("store %0d: its data have been announced and do not come", i);
  end
  // A load that has its data in M3 has taken them from the youngest older store that writes one of its bytes, or there is none.  Stores
  // without address do not count here: they look for the load later.
  logic [NLP-1:0][SQ_N-1:0] x3_c;  // stores with an address and the same lower bits, seen in M2
  logic [NLP-1:0] x3_bad;
  always_ff @(posedge clk)
    for (int p = 0; p < NLP; p++)
      for (int i = 0; i < SQ_N; i++) begin
        sqt_t d;
        d = m2[p].sq - {sq_wr[i], SQ_W'(i)};
        x3_c[p][i] <= sq_v[i] && d != '0 && 32'(d) <= SQ_N && !sq_amo[i] && !sq_fen[i] && sq_lo[i] && sq_va[i][11:3] == m2[p].va[11:3] &&
            (sq_msk[i] & bmask(
            m2[p].op[1:0], m2[p].va[2:0]
        )) != '0;
      end
  always_comb
    for (int p = 0; p < NLP; p++) begin
      sqt_t d, n;
      logic [SQ_N-1:0] e;
      n = '1;
      e = '0;
      for (int i = 0; i < SQ_N; i++) begin
        d = m3[p].sq - {sq_wr[i], SQ_W'(i)};
        if (x3_c[p][i] && d < n && !(sq_pok[i] && sq_pa[i] != m3_pa[p][PAW-1:12])) begin
          n = d;
          e = SQ_N'(1) << i;
        end
      end
      x3_bad[p] = m3_alive[p] & (m3[p].k == K_LD) & m3_ok[p] & ((e != '0) ? ~m3_fwd[p] | (m3_sfo[p] != e) : m3_fwd[p]);
    end
  a_fwd :
  assert property (@(posedge clk) disable iff (!rst_n) x3_bad == '0)
  else $error("a load takes its data from the wrong place: port %b", x3_bad);
  for (genvar p = 0; p < NLP; p++) begin : g_pr
    logic [63:0] x_d;
    always_ff @(posedge clk) x_d <= m3_dw[p];
    a_dat :  // the data are those that the queue has or gets
    assert property (@(posedge clk) disable iff (!rst_n) m3_alive[p] && m3_ok[p] && m3_fwd[p] |=> !sq_v[m4_sft[p][SQ_W-1:0]] || (
        sq_dok[m4_sft[p][SQ_W-1:0]] && sq_dat[m4_sft[p][SQ_W-1:0]] == x_d))
    else $error("load on port %0d: other data than those of the store", p);
  end
  for (genvar p = 0; p < NLP; p++) begin : g_ut
    a_ut :  // the store that a load waits for is one that is older and has no address
    assert property (@(posedge clk) disable iff (!rst_n) m3[p].v && m3_unk[p] |-> $onehot(m3_uo[p]))
    else $error("load on port %0d: no single store without address", p);
  end
`endif

  logic [LQ_N-1:0] lkl;
  logic [LQ_N-1:0] lcm;
  logic [SQ_N-1:0] skl;
  logic [  LQ_W:0] lkn;
  // The tails follow a kill one cycle late; nothing is dispatched for some cycles after it.
  logic            lk_v;
  logic [LQ_N-1:0] lkq;
  logic [SQ_N-1:0] skq;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      lk_v <= 1'b0;
      lkq  <= '0;
      skq  <= '0;
    end else begin
      lk_v <= kill.all | kill.valid;
      lkq  <= lkl;
      skq  <= skl;
    end
  logic uc_ldgo;
  always_comb begin
    lkn = '0;
    for (int i = 0; i < LQ_N; i++) begin
      lkl[i] = lq_v[i] & ~lcm[i] & is_killed(kill, lq_rob[i]);
      lkn    = lkn + (LQ_W+1)'(lkq[i]);
    end
  end
  // Committed loads leave the queue one cycle after their commit: only their number is registered, the choice of the
  // instructions that commit and the search for their entries are two cycles.  In between the entries (lcm) still look
  // valid, but a kill must not count them: they leave at the head, not at the tail.
  logic [$clog2(DW+1)-1:0] lcn;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) lcn <= '0;
    else lcn <= ($clog2(DW + 1))'($countones(c_ld));
  always_comb
    for (int i = 0; i < LQ_N; i++) begin
      logic [LQ_W-1:0] d;
      d      = LQ_W'(i) - lhd[LQ_W-1:0];
      lcm[i] = d < LQ_W'(lcn);
    end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lq_v <= '0;
      lq_exec <= '0;
      lq_fwv <= '0;
      lq_wa <= '0;
      lq_sk <= '0;
      lhd <= '0;
      ltl <= '0;
      for (int i = 0; i < LQ_N; i++) lq_st[i] <= LS_IDLE;
    end else begin
      for (int i = 0; i < LQ_N; i++) if (lq_st[i] == LS_TLB && mm_done) lq_st[i] <= LS_RDY;
      for (int i = 0; i < LQ_N; i++) if (lpo[i] & ~rs_v) lq_st[i] <= LS_PIPE;
      if (uc_ldgo) lq_st[lhd[LQ_W-1:0]] <= LS_UC;
      for (int p = 0; p < NLP; p++) begin
        if (m1_alive[p] && m1[p].k == K_LD) begin
          lq_st[m1[p].lq] <= LS_PIPE;
          lq_va[m1[p].lq] <= m1[p].va;
        end
        if (m4[p].v && m4[p].k == K_LD) begin
          lq_pa[m4[p].lq] <= m4_pa[p];
          // port 1 cannot report exceptions, port 0 not in the same cycle as a store: a replay on port 0 does
          if ((p != 0 && (m4_xc[p] | (m4_miss[p] & m4_lost))) || (p == 0 && ex_s && m4_xc[p]))
            lq_st[m4[p].lq] <= LS_RDY;
          else if (m4_ok[p] | m4_xc[p]) lq_st[m4[p].lq] <= LS_DONE;
          else if (m4_tm[p]) lq_st[m4[p].lq] <= LS_TLB;
          else if (m4_io[p]) lq_st[m4[p].lq] <= LS_HEAD;
          else if (m4_cfl[p]) begin
            lq_st[m4[p].lq]  <= LS_SQ;
            lq_wsq[m4[p].lq] <= m4_sft[p];
            lq_cov[m4[p].lq] <= m4_cov[p];
            // one store is passed at a time; the load waits until a second one has left the queue
            lq_sk[m4[p].lq]  <= FWD_SKIP & m4_pgm[p] & ~m4[p].sk;
            if (!m4_pgm[p]) lq_wa[m4[p].lq] <= 1'b0;  // the predictor has heard of it
          end else if (m4_dep[p]) begin
            lq_st[m4[p].lq] <= LS_STA;
            lq_wa[m4[p].lq] <= 1'b1;
            if (DEP_ON) lq_wsq[m4[p].lq] <= m4_ut[p];
            lq_sk[m4[p].lq] <= 1'b0;
          end else if (m4_skx[p]) begin
            lq_st[m4[p].lq] <= LS_RDY;
            lq_sk[m4[p].lq] <= 1'b0;
          end else if (mq_full) lq_st[m4[p].lq] <= LS_MFULL;
          else begin
            lq_st[m4[p].lq] <= LS_MSHR;
            lq_id[m4[p].lq] <= mq_id;
          end
          lq_exec[m4[p].lq] <= m4_ok[p];
          lq_fwv[m4[p].lq]  <= m4_fwd[p] & m4_ok[p];  // not for a load that reads the bus later
          lq_fwt[m4[p].lq]  <= m4_sft[p];
        end
      end
      lq_v <= lq_v & ~lcm;
      lhd  <= lhd + (LQ_W + 1)'(lcn);
      if (lk_v) ltl <= ltl - lkn;
      if (kill.all | kill.valid) begin
        lq_v <= lq_v & ~lkl & ~lcm;
      end else begin
        if (!lk_v) ltl <= ltg;
        for (int s = 0; s < DW; s++) if (dp_lqv[s]) lq_v[dp_lq[s][LQ_W-1:0]] <= 1'b1;
      end
      for (int s = 0; s < DW; s++)
      if (dp_lw[s]) begin
        lq_exec[dp_lq[s][LQ_W-1:0]] <= 1'b0;
        lq_fwv[dp_lq[s][LQ_W-1:0]]  <= 1'b0;
        lq_wa[dp_lq[s][LQ_W-1:0]]   <= 1'b0;
        lq_sk[dp_lq[s][LQ_W-1:0]]   <= 1'b0;
        lq_st[dp_lq[s][LQ_W-1:0]]   <= LS_IDLE;
      end
    end
  end

  always_ff @(posedge clk)
    for (int s = 0; s < DW; s++)
      if (dp_lw[s]) begin
        lq_rob[dp_lq[s][LQ_W-1:0]]  <= dp_rob[s];
        lq_op[dp_lq[s][LQ_W-1:0]]   <= dp_op[s][2:0];
        lq_pd[dp_lq[s][LQ_W-1:0]]   <= dp_pd[s];
        lq_rdv[dp_lq[s][LQ_W-1:0]]  <= dp_rdv[s];
        lq_fp[dp_lq[s][LQ_W-1:0]]   <= dp_rdfp[s];
        lq_sq[dp_lq[s][LQ_W-1:0]]   <= dp_sq[s];
        lq_dep[dp_lq[s][LQ_W-1:0]]  <= dp_dep[s];
        lq_dlo[dp_lq[s][LQ_W-1:0]]  <= dp_dlo[s];
        lq_dhi[dp_lq[s][LQ_W-1:0]]  <= dp_dhi[s];
        lq_hash[dp_lq[s][LQ_W-1:0]] <= dp_hash[s];
      end

  // ============================================================== store queue
  // ---- stores that missed the TLB are issued again after a walk
  logic [SQ_W-1:0] sr_ix;
  always_comb begin
    sr_v  = 1'b0;
    sr_ix = '0;
    for (int i = SQ_N - 1; i >= 0; i--)
    if (sq_v[i] & sq_tr[i]) begin
      sr_v  = 1'b1;
      sr_ix = SQ_W'(i);
    end
    sr_op          = '0;
    sr_op.v        = 1'b1;
    sr_op.k        = K_STA;
    sr_op.rob      = sq_rob[sr_ix];
    sr_op.sq       = {1'b0, sr_ix};
    sr_op.sq[SQ_W] = sq_wr[sr_ix];
    sr_op.op       = {1'b0, sq_sz[sr_ix]};
    sr_op.amo      = sq_amo[sr_ix] & ~sq_lr[sr_ix];
    sr_op.lr       = sq_lr[sr_ix];
    sr_op.cbo      = sq_cbo[sr_ix];
    sr_op.va       = {{24{sq_va[sr_ix][VAW-1]}}, sq_va[sr_ix]};
  end

  // ---- store data capture
  // pick an entry and its register | read the register file | write the queue
  // FWD_EARLY: the register is picked while it is written.  The announcement of its data can be taken back at this moment.  That is
  // late, so it does not take part in the choice: the register is just not read then.
  logic sd_p;
  logic [SQ_W-1:0] sd_px;
  logic [SQ_N-1:0] sdc, sdo, sdh, sdn;
  ptag_t se_tag, sd_tag;
  always_comb begin
    for (int i = 0; i < SQ_N; i++) begin
      sdc[i] = sq_v[i] & (sq_dwr[i] | (FWD_EARLY & sq_aq[i])) & ~sq_dok[i] & ~sq_fen[i] & ~sq_lr[i] & ~(se_v && se_x == SQ_W'(i)) &
          ~(sd_v && sd_ix == SQ_W'(i));
      sdn[i] = FWD_EARLY & ~sq_dwr[i] & ldv_hit(sq_al[i], cancel);
    end
    sdo   = sdc & ~thm(sh);
    sd_px = '0;
    for (int i = SQ_N - 1; i >= 0; i--) if ((|sdo) ? sdo[i] : sdc[i]) sd_px = SQ_W'(i);
    for (int i = 0; i < SQ_N; i++) sdh[i] = sd_px == SQ_W'(i);
    sd_p = (|sdc) & ~(|(sdh & sdn));
  end
  logic [SQ_N-1:0][$bits(ptag_t)-1:0] dtg;
  always_comb for (int i = 0; i < SQ_N; i++) dtg[i] = sq_dtag[i];
  lv_aomux #(
      .N(SQ_N),
      .W($bits(ptag_t))
  ) u_sdt (
      .sel(sdh),
      .d  (dtg),
      .y  (sd_tag)
  );
  assign std_tag = se_tag;
  always_ff @(posedge clk) begin
    se_tag <= sd_tag;
    case (sq_sz[se_x])
      2'd0:    sd_d <= {8{std_data[7:0]}};
      2'd1:    sd_d <= {4{std_data[15:0]}};
      2'd2:    sd_d <= {2{std_data[31:0]}};
      default: sd_d <= std_data;
    endcase
  end
`ifndef SYNTHESIS
  a_se :  // the register has been written before it is read
  assert property (@(posedge clk) disable iff (!rst_n) se_v |-> sq_dwr[se_x] || !sq_v[se_x])
  else $error("store %0d: its register is read before it is written", se_x);
  for (genvar p = 0; p < NMP; p++) begin : g_awr
    a_wr :
    assert property (@(posedge clk) disable iff (!rst_n) (!m2[p].v || m2_wr[p] == ((m2[p].k == K_STA) & ~m2[p].lr)) && dt_wr[p] == m2_wr[p]);
    a_kind :  // the ports have the operations that is_sta takes for granted
    assert property (@(posedge clk) disable iff (!rst_n) m1[p].v |-> is_sta(
        p, m1[p]
    ) == (m1[p].k == K_STA))
    else $error("operation %0d on port %0d of the memory pipeline", m1[p].k, p);
  end
  // valid bits and pointers agree, except in the cycle in which the tails still have to follow a kill
  a_lqn :
  assert property (@(posedge clk) disable iff (!rst_n) !lk_v |-> $countones(lq_v) == 32'(lcnt))
  else $error("load queue: valid entries and pointers differ");
  a_sqn :
  assert property (@(posedge clk) disable iff (!rst_n) !lk_v |-> $countones(sq_v) == 32'(scnt))
  else $error("store queue: valid entries and pointers differ");
  for (genvar s = 0; s < DW; s++) begin : g_dpa
    a_all :  // what goes has written its entry
    assert property (@(posedge clk) disable iff (!rst_n) (dp_lqv[s] |-> dp_lw[s]) and (dp_sqv[s] |-> dp_sw[s]))
    else $error("load/store queue: slot %0d goes without writing its entry", s);
    a_free :  // only free entries are written
    assert property (@(posedge clk) disable iff (!rst_n) !(dp_lw[s] && lq_v[dp_lq[s][LQ_W-1:0]]) && !(dp_sw[s] && sq_v[dp_sq[s][SQ_W-1:0]]))
    else $error("load/store queue: slot %0d writes an entry in use", s);
  end
  a_tail :  // the prepared tails are the sums of what goes
  assert property (@(posedge clk) disable iff (!rst_n)
    !(kill.all | kill.valid) |-> ltg == ltl + (LQ_W + 1)'($countones(
      dp_lqv
  )) && stg == stl + (SQ_W + 1)'($countones(
      dp_sqv
  )))
  else $error("load/store queue: tail");
  a_lk :
  assert property (@(posedge clk) disable iff (!rst_n) lk_v |-> dp_lqv == '0 && dp_sqv == '0)
  else $error("dispatch right after a kill");
  // an entry cannot be allocated again while its data are on the way: after a kill nothing is
  // dispatched for several cycles
  always_ff @(posedge clk or negedge rst_n)
    if (rst_n)
      for (int s = 0; s < DW; s++)
        if (dp_sqv[s] && !(kill.all | kill.valid))
          a_sd :
          assert (!(se_v && se_x == dp_sq[s][SQ_W-1:0]) && !(sd_v && sd_ix == dp_sq[s][SQ_W-1:0]))
          else $error("store data for an entry that is allocated");
`endif

  // ---- completion towards the ROB, one store per cycle.  FWD_EARLY: the oldest goes first, because the commit waits for it.  Without
  // that it is the one with the lowest index, which is not the oldest when the queue has wrapped around.  The kill is late: it does
  // not take part in the choice, a store that dies in this cycle is just not reported.
  logic            cs_v;
  logic [SQ_W-1:0] cs_ix;
  logic [SQ_N-1:0] csc, cso, cs_kl;
  always_comb begin
    for (int i = 0; i < SQ_N; i++) begin
      cs_kl[i] = is_killed(kill, sq_rob[i]);
      csc[i] = sq_v[i] & ~sq_rep[i] & ~sq_fen[i] & ((sq_amo[i] & ~sq_cbz[i]) ? sq_perf[i] : (sq_pok[i] & sq_dok[i]))
             & (FWD_EARLY | ~cs_kl[i]);
    end
    // from the head to the end of the queue: these are older than those from its beginning on
    cso   = csc & ~thm(sh) & {SQ_N{FWD_EARLY}};
    cs_v  = |csc;
    cs_ix = '0;
    for (int i = SQ_N - 1; i >= 0; i--) if ((|cso) ? cso[i] : csc[i]) cs_ix = SQ_W'(i);
  end
  logic cpq_v;
  rob_t cpq_rob;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cpq_v   <= 1'b0;
      cpq_rob <= '0;
    end else begin
      cpq_v   <= cs_v & ~(FWD_EARLY & cs_kl[cs_ix]);
      cpq_rob <= sq_rob[cs_ix];
    end
  assign cp_st_v   = cpq_v & ~is_killed(kill, cpq_rob);
  assign cp_st_rob = cpq_rob;

  // ---- head of the queue: drain into the write buffer / uncached / fence
  logic h_v, h_cm, h_pop, uc_stgo, uc_stdone, uc_idle;
  logic [PAW-1:0] h_pa;
  typedef enum logic [2:0] {
    AM_IDLE,
    AM_RD,
    AM_PIPE,
    AM_WAIT,
    AM_WR,
    AM_SCR,
    AM_SCW,
    AM_FIN
  } am_e;
  am_e ast;
  // The head entry is read one cycle ahead (this entry and the next one, chosen
  // by the pop).  Its contents never change after commit; the flags of an entry
  // that is not committed yet are at most one cycle old, which only delays it.
  typedef struct packed {
    logic           v,   amo, lr, cbo, fen, unc, pok, dok, perf, rdv;
    logic [1:0]     sz;
    logic [4:0]     aop;
    logic [7:0]     msk;
    logic [PRW-1:0] pd;
    rob_t           rob;
    logic [PAW-1:0] pa;
    logic [63:0]    dat;
  } sqh_t;
  sqh_t h, h0, h1;
  function automatic logic [SQ_W-1:0] inc(input logic [SQ_W-1:0] x);
    return x + 1'b1;
  endfunction
  logic [SQ_W-1:0] sh1;
  assign sh1 = inc(sh);
  always_comb begin
    h0 = '{
        v: sq_v[sh],
        amo: sq_amo[sh],
        lr: sq_lr[sh],
        cbo: sq_cbo[sh],
        fen: sq_fen[sh],
        unc: sq_unc[sh],
        pok: sq_pok[sh],
        dok: sq_dok[sh],
        perf: sq_perf[sh] | (ast == AM_FIN),
        rdv: sq_rdv[sh],
        sz: sq_sz[sh],
        aop: sq_aop[sh],
        msk: sq_msk[sh],
        pd: sq_pd[sh],
        rob: sq_rob[sh],
        pa: {sq_pa[sh], sq_va[sh][11:0]},
        dat: sq_dat[sh]
    };
    h1 = '{
        v: sq_v[sh1],
        amo: sq_amo[sh1],
        lr: sq_lr[sh1],
        cbo: sq_cbo[sh1],
        fen: sq_fen[sh1],
        unc: sq_unc[sh1],
        pok: sq_pok[sh1],
        dok: sq_dok[sh1],
        perf: sq_perf[sh1],
        rdv: sq_rdv[sh1],
        sz: sq_sz[sh1],
        aop: sq_aop[sh1],
        msk: sq_msk[sh1],
        pd: sq_pd[sh1],
        rob: sq_rob[sh1],
        pa: {sq_pa[sh1], sq_va[sh1][11:0]},
        dat: sq_dat[sh1]
    };
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) h <= '0;
    else h <= h_pop ? h1 : h0;
  assign h_v  = (scnt != 0) & h.v;
  assign h_cm = h_v & (shd != scm);
  assign h_pa = h.pa;
  logic h_st;
  assign h_st = h_cm & ~h.amo & ~h.fen;
  logic h_z;  // cbo.zero
  assign h_z = h.cbo & ~h.lr;

  // ---- atomics, executed by the oldest instruction only
  logic [63:0] aold, anew;
  logic [MSW-1:0] amid;
  logic           amfull;
  logic           rsv_v;
  logic [PAW-1:3] rsv_a;
  logic           rsv_out;  // the line of the reservation leaves the cache
  logic           sc_f;  // the sc has failed
  logic a_go, a_enq, sc_ok;
  assign a_go  = h_v & ~h_cm & h.amo & ~h_z & h.pok & (h.lr | h.dok) & ~h.perf
               & rob_head_v & (h.rob == rob_head) & ~kill.all;
  assign sc_ok = rsv_v & (rsv_a == h_pa[PAW-1:3]);
  always_comb begin
    logic [63:0] a, b, r;
    logic lt, ltu, w;
    w   = (h.sz == 2'd2);
    a   = w ? {{32{aold[31]}}, aold[31:0]} : aold;
    b   = w ? {{32{h.dat[31]}}, h.dat[31:0]} : h.dat;
    lt  = ($signed(a) < $signed(b));
    ltu = w ? (a[31:0] < b[31:0]) : (a < b);
    case (h.aop)
      AMO_ADD:  r = a + b;
      AMO_XOR:  r = a ^ b;
      AMO_OR:   r = a | b;
      AMO_AND:  r = a & b;
      AMO_MIN:  r = lt ? a : b;
      AMO_MAX:  r = lt ? b : a;
      AMO_MINU: r = ltu ? a : b;
      AMO_MAXU: r = ltu ? b : a;
      default:  r = b;  // SWAP, SC
    endcase
    anew = w ? {2{r[31:0]}} : r;
  end
  assign am_req = (ast == AM_RD);
  always_comb begin
    am_op     = '0;
    am_op.v   = 1'b1;
    am_op.k   = K_AMO;
    am_op.rob = h.rob;
    am_op.sq  = shd;
    am_op.op  = {1'b0, h.sz};
    am_op.lr  = h.lr;
    am_op.rdv = h.rdv;
    am_op.pd  = h.pd;
    am_op.va  = {24'd0, h_pa};
  end
  // the result is registered: one extra cycle after a memory read
  logic [63:0] anew_q;
  logic        a_rdy;
  logic        cb_done;
  logic cb_req, cb_busy;
  always_ff @(posedge clk) anew_q <= anew;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) a_rdy <= 1'b0;
    else a_rdy <= (ast == AM_WR) | (ast == AM_IDLE);
  assign a_enq = (ast == AM_WR) & a_rdy;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ast <= AM_IDLE;
      aold <= '0;
      amid <= '0;
      amfull <= 1'b0;
      rsv_v <= 1'b0;
      rsv_a <= '0;
    end else begin
      case (ast)
        AM_IDLE: begin
          aold <= '0;  // in every idle cycle: a_go is late
          sc_f <= ~sc_ok;
          if (a_go)
            ast <= h.cbo ? ((h.unc | cb_done) ? AM_FIN : AM_IDLE) : (h.aop != AMO_SC) ? AM_RD : sc_ok ? AM_WR : AM_SCR;
        end
        AM_RD:
        if (am_gnt) begin
          ast <= AM_PIPE;
          if (h.lr) begin  // from here on, because the line can leave the cache behind the read
            rsv_v <= 1'b1;
            rsv_a <= h_pa[PAW-1:3];
          end
        end
        AM_PIPE:
        if (kill.all) begin  // after a bus error, by its trap
          ast   <= AM_IDLE;
          rsv_v <= 1'b0;
        end else if (m4[0].v && m4[0].k == K_AMO && !m4_xc[0]) begin
          aold <= m4_dw >> {h_pa[2:0], 3'b0};
          if (m4_ok[0]) begin
            ast <= h.lr ? AM_FIN : AM_WR;
          end else begin
            ast <= AM_WAIT;
            amid <= mq_id;
            amfull <= mq_full;
          end
        end
        AM_WAIT: if (amfull ? ~(&ms_v) : (~ms_v[amid] | ms_beat[amid][h_pa[5:4]])) ast <= AM_RD;
        AM_WR:   if (a_rdy & enq_rdy) ast <= (h.aop == AMO_SC) ? AM_SCR : AM_FIN;
        AM_SCR:
        if (inj_gnt) begin
          ast   <= AM_SCW;
          rsv_v <= 1'b0;
        end
        AM_SCW:  if (m4[0].v && m4[0].k == K_INJ && m4[0].sc) ast <= AM_FIN;  // result is written
        default: ast <= AM_IDLE;  // AM_FIN: mark as performed
      endcase
      // Behind a cache-block operation the program can see what a device has written, and then an SC has to fail.  The same when
      // the line has left the cache for another reason: it comes back with what is in the memory.
      if (cb_req | rsv_out) rsv_v <= 1'b0;
    end
  end

  // Cache-block operations: the machine above waits in AM_IDLE for the cache, cbo.zero after its commit at the head of the
  // queue.  All older stores have to be in the cache before, and younger ones come behind it, so the write buffer stays empty.
  // Without effect outside of the memory.
  // cbo.zero in a page that must not be cached (h.unc): the line becomes zero in the cache like any other (zph 0), is written
  // back and dropped (1), and the next instruction has to wait until the memory has it (2).
  logic [1:0] zph;
  logic z_end;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cb_req <= 1'b0;
      zph <= '0;
      z_end <= 1'b0;
    end else begin
      cb_req <= ((a_go & (ast == AM_IDLE) & h.cbo & ~h.unc) | (h_cm & h_z & ~zph[1])) & wb_empty & ~cb_done;
      if (h_cm & h_z & h.unc & cb_done) zph <= zph + 2'd1;
      if (z_end) zph <= '0;
      z_end <= zph[1] & ~cb_busy & ~z_end;
    end

  // ---- uncached accesses
  typedef enum logic [2:0] {
    U_IDLE,
    U_REQ,
    U_RSP,
    U_INJ
  } uc_e;
  uc_e ust;
  logic ucw, ucerr;
  logic [63:0] ucd;
  logic [LQ_W-1:0] lh;
  assign lh = lhd[LQ_W-1:0];
  assign uc_idle = (ust == U_IDLE);
  // Neither goes ahead of a line that a cache-block operation is writing back: it can be a part of this line.
  assign uc_stgo = uc_idle & h_st & h.unc & wb_empty & ~cb_busy;
  assign uc_ldgo  = uc_idle & ~uc_stgo & lq_v[lh] & (lq_st[lh] == LS_HEAD) & rob_head_v & (lq_rob[lh] == rob_head)
                  & (shd == lq_sq[lh]) & wb_empty & ~cb_busy & ~kill.all;
  assign uc_stdone = (ust == U_RSP) & uc_rsp & ucw;
  assign uc_req = (ust == U_REQ);
  assign uc_we = ucw;
  assign uc_addr = ucw ? h_pa : lq_pa[lh];
  assign uc_size = ucw ? h.sz : lq_op[lh][1:0];
  assign uc_wdata = h.dat;
  assign uc_wstrb = h.msk;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ust   <= U_IDLE;
      ucw   <= 1'b0;
      ucd   <= '0;
      ucerr <= 1'b0;
    end else
      case (ust)
        U_IDLE:
        if (uc_stgo | uc_ldgo) begin
          ust <= U_REQ;
          ucw <= uc_stgo;
        end
        U_REQ:   if (uc_ack) ust <= U_RSP;
        U_RSP:
        if (uc_rsp) begin
          ucd   <= uc_rdata;
          ucerr <= uc_err;
          ust   <= ucw ? U_IDLE : U_INJ;
        end
        default: if (inj_gnt) ust <= U_IDLE;
      endcase

  assign inj_req = (ust == U_INJ) | (ast == AM_SCR);
  always_comb begin
    inj_op   = '0;
    inj_op.v = 1'b1;
    inj_op.k = K_INJ;
    if (ast == AM_SCR) begin
      inj_op.rob = h.rob;
      inj_op.op  = 3'd3;
      inj_op.sc  = 1'b1;
      inj_op.rdv = h.rdv;
      inj_op.pd  = h.pd;
      inj_op.inj = {63'd0, sc_f};
    end else begin
      inj_op.rob = lq_rob[lh];
      inj_op.lq = lh;
      inj_op.op = lq_op[lh];
      inj_op.rdv = lq_rdv[lh];
      inj_op.rdfp = lq_fp[lh];
      inj_op.pd = lq_pd[lh];
      inj_op.va = {61'd0, lq_pa[lh][2:0]};
      inj_op.inj = ucd;
      inj_op.injerr = ucerr;
    end
  end

  // ---- write buffer port and pops
  logic enq_blk, wb_drain_n;
  assign enq_v = a_enq | (h_st & ~h.unc);
  assign enq_pa = h_pa[PAW-1:3];
  assign enq_mask = h.msk;
  assign enq_data = h.amo ? anew_q : h.dat;
  assign h_pop    = (h_st & ~h.unc & enq_rdy) | uc_stdone
                  | (h_cm & h.amo & (~h_z | (cb_done & ~h.unc) | z_end)) | (h_cm & h.fen & wb_empty & uc_idle & ~cb_busy);
  assign wb_drain_n = drain_req | (h_cm & (h.fen | h.unc)) | (h_v & h.cbo) | enq_blk
                  | (lq_v[lh] & (lq_st[lh] == LS_HEAD) & (lq_rob[lh] == rob_head));
  // registered: the write buffer schedule depends on the array grant
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      enq_blk  <= 1'b0;
      wb_drain <= 1'b0;
    end else begin
      enq_blk  <= enq_v & ~enq_rdy;
      wb_drain <= wb_drain_n;
    end
  // Committed stores are marked one cycle after their commit, like the loads: scs has those that are marked in this cycle.
  // Whoever asks whether a store has committed has to look at both.
  logic [$clog2(DW+1)-1:0] scn;
  logic [        SQ_N-1:0] scs;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) scn <= '0;
    else scn <= ($clog2(DW + 1))'($countones(c_st));
  always_comb
    for (int i = 0; i < SQ_N; i++) begin
      logic [SQ_W-1:0] d;
      d      = SQ_W'(i) - scm[SQ_W-1:0];
      scs[i] = d < SQ_W'(scn);
    end
  assign ev_st = 3'($countones(scs & ~sq_fen & ~sq_lr));
  // ------------------------------------------------------------- performance
  // lq_ms: the load has missed the cache at least once; lq_tm, sq_tm: it had no translation.  At most DW neighbours of the queue
  // retire in a cycle: one place for each remainder of their number.
  logic [LQ_N-1:0] lq_ms, lq_tm;
  logic [SQ_N-1:0] sq_tm;
  logic sc_bad;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      lq_ms  <= '0;
      lq_tm  <= '0;
      sq_tm  <= '0;
      sc_bad <= 1'b0;
    end else begin
      for (int p = 0; p < NLP; p++)
      if (m4[p].v && m4[p].k == K_LD) begin
        if (m4_miss[p]) lq_ms[m4[p].lq] <= 1'b1;
        if (m4_tm[p]) lq_tm[m4[p].lq] <= 1'b1;
      end
      if (m4[SP].v && is_sta(SP, m4[SP]) && m4_tm[SP]) sq_tm[m4[SP].sq[SQ_W-1:0]] <= 1'b1;
      for (int s = 0; s < DW; s++) begin
        if (dp_lw[s]) begin
          lq_ms[dp_lq[s][LQ_W-1:0]] <= 1'b0;
          lq_tm[dp_lq[s][LQ_W-1:0]] <= 1'b0;
        end
        if (dp_sw[s]) sq_tm[dp_sq[s][SQ_W-1:0]] <= 1'b0;
      end
      sc_bad <= (ast == AM_SCR) & inj_gnt & ~sc_ok;
    end
  always_comb begin
    ev_ls = '0;
    for (int i = 0; i < LQ_N; i++) begin
      ev_ls.ld_miss[i%DW] |= lcm[i] & lq_ms[i];
      ev_ls.ld_fwd[i%DW] |= lcm[i] & lq_fwv[i];
      ev_ls.tlb_ld[i%DW] |= lcm[i] & lq_tm[i];
    end
    for (int p = 0; p < NLP; p++) begin
      ev_ls.wait_st[p]  = m4[p].v & (m4[p].k == K_LD) & m4_cfl[p];
      ev_ls.wait_sta[p] = m4[p].v & (m4[p].k == K_LD) & m4_dep[p];
    end
    ev_ls.tlb_st = 3'($countones(scs & sq_tm & ~sq_lr));
    ev_ls.retry = |rpl_n;  // a grant in the last cycle
    ev_ls.sb_full = enq_blk;
    ev_ls.amo = (ast == AM_FIN) & ~h.cbo;
    ev_ls.sc_fail = sc_bad;
    ev_ls.fence = 3'($countones(scs & sq_fen));
    // not both: one of h.cbo waits for all cbo.zero before it
    ev_ls.cbo = 3'($countones(scs & sq_cbz)) | 3'((ast == AM_FIN) & h.cbo);
  end
  assign drained  = (shd == scm) & (scn == '0) & wb_empty & uc_idle & ~cb_busy;
  assign fen_wait = |(sq_v & (sq_cm | scs) & sq_fen);

  logic [SQ_W:0] skn;
  always_comb begin
    skn = '0;
    for (int i = 0; i < SQ_N; i++) begin
      skl[i] = sq_v[i] & ~sq_cm[i] & ~scs[i] & is_killed(kill, sq_rob[i]);
      skn    = skn + (SQ_W+1)'(skq[i]);
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sq_v <= '0;
      sq_cm <= '0;
      sq_lo <= '0;
      sq_pok <= '0;
      sq_dok <= '0;
      sq_dwr <= '0;
      sq_unc <= '0;
      sq_tw <= '0;
      sq_tr <= '0;
      sq_wr <= '0;
      sq_rep <= '0;
      sq_perf <= '0;
      sq_amo <= '0;
      sq_lr <= '0;
      sq_cbo <= '0;
      sq_fen <= '0;
      shd <= '0;
      scm <= '0;
      stl <= '0;
      sd_v <= 1'b0;
      sd_ix <= '0;
      se_v <= 1'b0;
      se_x <= '0;
    end else begin
      // data
      se_v  <= sd_p;
      se_x  <= sd_px;
      sd_v  <= se_v;
      sd_ix <= se_x;
      if (sd_v) sq_dok[sd_ix] <= 1'b1;
      for (int i = 0; i < SQ_N; i++)
      for (int k = 0; k < NWR; k++) if (wr_v[k] && wr_tag[k] == sq_dtag[i]) sq_dwr[i] <= 1'b1;
      // address
      if (m1_alive[SP] && is_sta(SP, m1[SP])) begin
        sq_lo[m1[SP].sq[SQ_W-1:0]] <= 1'b1;
      end
      for (int i = 0; i < SQ_N; i++)
      if (sq_tw[i] && mm_done) begin
        sq_tw[i] <= 1'b0;
        sq_tr[i] <= 1'b1;
      end
      if (sr_gnt) sq_tr[sr_ix] <= 1'b0;
      if (m3_alive[SP] && is_sta(SP, m3[SP])) begin
        if (m3_tm[SP]) sq_tw[m3[SP].sq[SQ_W-1:0]] <= 1'b1;
        else if (!m3_xc[SP] && !m3_pmx[SP]) begin
          sq_pok[m3[SP].sq[SQ_W-1:0]] <= 1'b1;
          sq_unc[m3[SP].sq[SQ_W-1:0]] <= m3_io[SP] & ~(m3_un[SP] & m3[SP].cbo & m3[SP].lr);
        end
      end
      if (cs_v) sq_rep[cs_ix] <= 1'b1;
      if (ast == AM_FIN) sq_perf[sh] <= 1'b1;
      // commit and pop
      scm   <= scm + (SQ_W + 1)'(scn);
      sq_cm <= sq_cm | scs;
      if (h_pop) begin
        sq_v[sh] <= 1'b0;
        sq_cm[sh] <= 1'b0;
        shd <= shd + 1'b1;
      end
      // kill / allocate
      if (lk_v) stl <= stl - skn;
      if (kill.all | kill.valid) begin
        for (int i = 0; i < SQ_N; i++)
        if (skl[i]) begin
          sq_v[i]  <= 1'b0;
          sq_tw[i] <= 1'b0;
          sq_tr[i] <= 1'b0;
        end
      end else begin
        if (!lk_v) stl <= stg;
        for (int s = 0; s < DW; s++) if (dp_sqv[s]) sq_v[dp_sq[s][SQ_W-1:0]] <= 1'b1;
      end
      for (int s = 0; s < DW; s++)
      if (dp_sw[s]) begin
        logic [SQ_W-1:0] x;
        x = dp_sq[s][SQ_W-1:0];
        sq_cm[x]   <= 1'b0;
        sq_lo[x]   <= 1'b0;
        sq_pok[x]  <= 1'b0;
        sq_dok[x]  <= 1'b0;
        sq_wr[x]   <= dp_sq[s][SQ_W];
        sq_dwr[x]  <= dp_dwr[s];
        sq_unc[x]  <= 1'b0;
        sq_tw[x]   <= 1'b0;
        sq_tr[x]   <= 1'b0;
        sq_rep[x]  <= 1'b0;
        sq_perf[x] <= 1'b0;
        sq_amo[x]  <= (dp_fu[s] == FU_AMO);
        sq_fen[x]  <= (dp_fu[s] == FU_FENCE);
        sq_lr[x]   <= (dp_fu[s] == FU_AMO) & ((dp_op[s][4:0] == AMO_LR) | is_cbo(dp_op[s][4:0]));
        sq_cbo[x]  <= (dp_fu[s] == FU_AMO) & (is_cbo(dp_op[s][4:0]) | is_cbz(dp_op[s][4:0]));
      end
    end
  end
  always_ff @(posedge clk) begin
    if (sd_v) sq_dat[sd_ix] <= sd_d;
    if (m1_alive[SP] && is_sta(SP, m1[SP])) begin
      sq_va[m1[SP].sq[SQ_W-1:0]]  <= m1[SP].va[VAW-1:0];
      sq_msk[m1[SP].sq[SQ_W-1:0]] <= bmask(m1[SP].op[1:0], m1[SP].va[2:0]);
    end
    if (m3_alive[SP] && is_sta(SP, m3[SP])) sq_pa[m3[SP].sq[SQ_W-1:0]] <= m3_pa[SP][PAW-1:12];
    for (int s = 0; s < DW; s++)
    if (dp_sw[s]) begin
      logic [SQ_W-1:0] x;
      x = dp_sq[s][SQ_W-1:0];
      sq_rob[x]  <= dp_rob[s];
      sq_aop[x]  <= dp_op[s][4:0];
      sq_sz[x]   <= (dp_fu[s] == FU_AMO) ? {1'b1, ~dp_w[s]} : dp_op[s][1:0];
      sq_rdv[x]  <= dp_rdv[s];
      sq_pd[x]   <= dp_pd[s];
      sq_dtag[x] <= dp_dtag[s];
    end
  end

  // =============================================================== page walks
  typedef enum logic [1:0] {
    PT_IDLE,
    PT_PIPE,
    PT_WAIT
  } pt_e;
  pt_e            pst;
  logic           m4_err;
  logic [MSW-1:0] pmid;
  logic pmfull, pcfl;
  assign pt_go = pt_req & (pst == PT_IDLE) & ~pt_rsp;
  always_comb begin
    pt_op = '0;
    pt_op.v = 1'b1;
    pt_op.k = K_PTW;
    pt_op.op = 3'd3;
    pt_op.va = {24'd0, pt_pa};
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      pst <= PT_IDLE;
      pmid <= '0;
      pmfull <= 1'b0;
      pcfl <= 1'b0;
      pt_rsp <= 1'b0;
      pt_data <= '0;
      pt_err <= 1'b0;
    end else begin
      pt_rsp <= 1'b0;
      case (pst)
        PT_IDLE: if (pt_gnt) pst <= PT_PIPE;
        PT_PIPE:
        if (m4[0].v && m4[0].k == K_PTW) begin
          if (m4_ok[0]) begin
            pt_rsp <= 1'b1;
            pt_data <= m4_dw;
            pt_err <= m4_err;
            pst <= PT_IDLE;
          end else begin
            pst <= PT_WAIT;
            pmid <= mq_id;
            pmfull <= mq_full;
            pcfl <= m4_cfl[0];
          end
        end
        default:
        if (pcfl | (pmfull ? ~(&ms_v) : (~ms_v[pmid] | ms_beat[pmid][pt_pa[5:4]]))) pst <= PT_IDLE;
      endcase
    end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) m4_err <= 1'b0;
    else m4_err <= dc_m3_err[0] | m3_deny[0];

  // DTLB misses: stores first, then loads (any order, all waiters retry)
  logic tq_v, tq_st, trq_v, trq_b, trq_st, trq_old;
  logic [26:0] tq_vpn, trq_vpn;
  always_comb begin
    // binary trees in heap order: node k selects between 2k+1 and 2k, node 1 is the result
    logic [2*LQ_N-1:0]       lv;
    logic [2*LQ_N-1:0][26:0] lp;
    logic [2*SQ_N-1:0]       sv;
    logic [2*SQ_N-1:0][27:0] sp;
    lv = '0;
    lp = '0;
    sv = '0;
    sp = '0;
    for (int i = 0; i < LQ_N; i++) begin
      lv[LQ_N+i] = lq_v[i] & (lq_st[i] == LS_TLB);
      lp[LQ_N+i] = lq_va[i][38:12];
    end
    for (int i = 0; i < SQ_N; i++) begin
      sv[SQ_N+i] = sq_v[i] & sq_tw[i];
      sp[SQ_N+i] = {~sq_lr[i], sq_va[i][38:12]};
    end
    for (int k = LQ_N - 1; k > 0; k--) begin
      lv[k] = lv[2*k+1] | lv[2*k];
      lp[k] = lv[2*k+1] ? lp[2*k+1] : lp[2*k];
    end
    for (int k = SQ_N - 1; k > 0; k--) begin
      sv[k] = sv[2*k+1] | sv[2*k];
      sp[k] = sv[2*k+1] ? sp[2*k+1] : sp[2*k];
    end
    tq_v = lv[1] | sv[1];
    {tq_st, tq_vpn} = sv[1] ? sp[1] : {1'b0, lp[1]};
  end
  assign mm_req = trq_v;
  assign mm_vpn = trq_vpn;
  assign mm_st  = trq_st;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      trq_v <= 1'b0;
      trq_b <= 1'b0;
      trq_old <= 1'b0;
      trq_vpn <= '0;
      trq_st <= 1'b0;
      fr_v <= 1'b0;
      fr_vpn <= '0;
      fr_st <= 1'b0;
      fr_cause <= '0;
    end else begin
      if (mm_ack) begin
        trq_v <= 1'b0;
        trq_b <= 1'b1;
      end
      if (mm_done) trq_b <= 1'b0;
      if (!trq_v && !trq_b && !mm_done && tq_v) begin
        trq_v   <= 1'b1;
        trq_old <= 1'b0;
        trq_vpn <= tq_vpn;
        trq_st  <= tq_st;
      end
      // a walk that began before a flush saw the old context: its fault is void
      if (kill.all | tlb_flush) trq_old <= 1'b1;
      if (kill.all | tlb_flush) fr_v <= 1'b0;
      else if (mm_done && mm_flt && !trq_old) begin
        fr_v <= 1'b1;
        fr_vpn <= trq_vpn;
        fr_st <= trq_st;
        fr_cause <= mm_cause;
      end
    end

  // also stores that are not cached, when the memory has answered.  Without any byte: the whole line is zero
  logic tr_z;
  assign tr_z       = cb_done & is_cbz(h.aop) & ~zph[0];
  assign tr_st_v    = (enq_v & enq_rdy) | (uc_stdone & pa_cacheable(h_pa, dram_end)) | tr_z;
  assign tr_st_pa   = {enq_pa, 3'b000};
  assign tr_st_mask = enq_mask & {8{~tr_z}};
  assign tr_st_data = enq_data;

  // ==================================================================== cache
  logic [NLP-1:0] dc_m1_rd, dc_m3_v;
  logic [NLP-1:0][   11:3] dc_m1_idx;
  logic [NLP-1:0][PAW-1:3] dc_m2_pa;
  logic [NLP-1:0][PAW-1:3] dc_m3_pa;
  always_comb
    for (int p = 0; p < NLP; p++) begin
      dc_m1_rd[p]  = m1[p].v & (m1[p].k == K_LD | m1[p].k == K_PTW | m1[p].k == K_AMO);
      dc_m3_v[p]   = m3[p].v & (m3[p].k == K_LD | m3[p].k == K_PTW | m3[p].k == K_AMO);
      dc_m1_idx[p] = m1[p].va[11:3];
      dc_m2_pa[p]  = m2_pa[p][PAW-1:3];
      dc_m3_pa[p]  = m3_pa[p][PAW-1:3];
    end
  lv_dcache u_dc (
      .clk,
      .rst_n,
      .arr_gnt,
      .arr_urgent,
      .arr_urg_n,
      .m1_rd   (dc_m1_rd),
      .m1_idx  (dc_m1_idx),
      .m3_v    (dc_m3_v),
      .m2_pa   (dc_m2_pa),
      .m3_pa   (dc_m3_pa),
      .m3_hit  (dc_m3_hit),
      .m3_err  (dc_m3_err),
      .m3_data (dc_m3_data),
      .mq_v,
      .mq_pa   (mq_pa[PAW-1:4]),
      .mq_full,
      .mq_id,
      .ms_v,
      .ms_beat,
      .enq_v,
      .enq_pa,
      .enq_mask,
      .enq_data,
      .enq_rdy,
      .wb_empty,
      .wb_drain,
      .clean_req,
      .clean_done,
      .cb_req,
      .cb_line (h_pa[PAW-1:6]),
      .cb_wr   (h.aop[0] | zph[0]),
      .cb_inv  (h.aop[1]),
      .cb_zero (is_cbz(h.aop) & ~zph[0]),
      .cb_done,
      .cb_busy,
      .rsv_line(rsv_a[PAW-1:6]),
      .rsv_out,
      .ar_valid,
      .ar_ready,
      .ar_addr,
      .ar_id,
      .r_valid,
      .r_id,
      .r_data,
      .r_err,
      .r_last,
      .aw_valid,
      .aw_ready,
      .aw_addr,
      .aw_id,
      .w_valid,
      .w_ready,
      .w_data,
      .w_last,
      .b_valid,
      .b_id,
      .ev_miss (ev_dcmiss),
      .ev_dc,
      .tag_req (dc_tag_req),
      .tag_rd  (dc_tag_rd),
      .dat_req (dc_dat_req),
      .dat_rd  (dc_dat_rd)
  );
`ifndef SYNTHESIS
  // Pointer masking.  An address passes the check in M2 if it exists after the masking: va_bad and va_fit agree
  for (genvar p = 0; p < NMP; p++) begin : g_pma
    logic [63:0] a;
    assign a = va_fit(m2[p].va, vc.pm, vc.vm);
    a_pmc :
    assert property (@(posedge clk) disable iff (!rst_n) m2[p].v && (m2[p].k == K_LD || m2[p].k == K_STA) |->
        m2_nc[p] == (vc.vm ? a[63:39] != {25{a[38]}} : a[63:PAW] != '0))
    else $error("pointer masking: the check of an address differs");
  end
  a_pmr :
  assert property (@(posedge clk) disable iff (!rst_n) vc.pm != 2'd1)
  else $error("pointer masking: the reserved setting");
  a_pmi :  // 40 bits of the address are enough for the report of a load from a device
  assert property (@(posedge clk) disable iff (!rst_n) ex_l && !ex_s && m4[0].k == K_INJ |-> ex.tval == va_fit(
      lq_va[m4[0].lq], vc.pm, vc.vm
  ))
  else $error("pointer masking: address of a bus error");
  // What retires has been translated and masked in the context that is valid at this time.  The queues see a commit one cycle
  // later, and the next instruction cannot have changed the context by then.
  vmctx_t lq_vc[0:LQ_N-1], sq_vc[0:SQ_N-1];
  always_ff @(posedge clk)
    for (int p = 0; p < NMP; p++) begin
      if (m2[p].v && m2[p].k == K_LD) lq_vc[m2[p].lq] <= vc;
      if (m2[p].v && m2[p].k == K_STA) sq_vc[m2[p].sq[SQ_W-1:0]] <= vc;
    end
  always_ff @(posedge clk or negedge rst_n)
    if (rst_n) begin
      for (int i = 0; i < LQ_N; i++)
      if (lq_v[i] && lcm[i])
        a_lvc :
        assert (lq_vc[i] == dvm)
        else $error("a load retires that was translated in another context");
      for (int i = 0; i < SQ_N; i++)
      if (sq_v[i] && scs[i] && !sq_fen[i])
        a_svc :
        assert (sq_vc[i] == dvm)
        else $error("a store retires that was translated in another context");
    end
`endif
endmodule
