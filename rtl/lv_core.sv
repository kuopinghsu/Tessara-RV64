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
// lv_core : out-of-order RV64GC core with one AXI4 master, `LV_ISSUE instructions per cycle
//
//   F0 F1 F2 | D | RN | DS | IS | RR | EX ...      (see docs/architecture.md)
//
// This module connects the units and holds what lies between them.  Its sections:
//
//   frontend            lv_frontend: fetch, branch prediction, decode
//   RN                  check of the predicted direct jumps, redirect for branches that only the
//                       direction tables know, renaming (lv_rename)
//   DS                  entries in the reorder buffer, load and store queue and issue queues, state
//                       of the source registers
//   issue queues        lv_iq: one for each ALU, one for memory, one for the FPU; order of the
//                       instructions for in-order issue (`LV_OOO = 0)
//   RR                  register files (lv_rf) and bypass (lv_byp)
//   EX                  ALUs and branch units, training of the direction tables; CSR and system
//                       instructions, which wait until they are the oldest; multiplier and divider
//                       (lv_exu.sv)
//   FP pipe             operands and results of the unit behind lv_fpu_if
//   long-latency port   the integer write port that multiplier, FPU, CSR reads and divider share
//   write-back          write ports of the register files
//   LSU                 lv_lsu with the D-cache, lv_mmu, lv_biu
//   ROB and CSRs        lv_rob, lv_csr
//   trace               commit trace and event pulses, for simulation
//
// Up to 8 instructions start per cycle with `LV_ISSUE = 4: 4 integer, 2 loads, 1 store address and
// 1 FP; 5 with 2 and 3 with 1.  Loads wake their consumers before the hit is known; every value
// carries a vector of the unconfirmed loads it depends on (ldv in lv_pkg), and a cancel sends
// exactly these consumers back.
//
// The core contains no large memory: each one is a pair of ports sram_*, with the contract in
// lv_pkg.  lv_top is the core with its memories and the debug module.
// ============================================================================
module lv_core
  import lv_pkg::*;
(
    input  logic                             clk,
    /* verilator lint_off SYNCASYNCNET */  // also read by assertions
    input  logic                             rst_n,
    /* verilator lint_on SYNCASYNCNET */
    input  logic        [     PAW-1:0]       boot_pc,
    input  logic        [     PAW-1:0]       dram_end,         // first address above main memory
    input  logic        [        63:0]       mtime,
    input  logic                             irq_msip,
    irq_mtip,
    irq_meip,
    irq_seip,
    output logic                             wfi_idle,
    input  dbg_req_t                         dbg_req,          // debug module, see lv_dbg
    output dbg_rsp_t                         dbg_rsp,
    // AXI4 master
    output logic                             m_arvalid,
    input  logic                             m_arready,
    output logic        [     PAW-1:0]       m_araddr,
    output logic        [ AXI_IDW-1:0]       m_arid,
    output logic        [         7:0]       m_arlen,
    output logic        [         2:0]       m_arsize,
    output logic        [         1:0]       m_arburst,
    input  logic                             m_rvalid,
    output logic                             m_rready,
    input  logic        [  AXI_DW-1:0]       m_rdata,
    input  logic        [ AXI_IDW-1:0]       m_rid,
    input  logic        [         1:0]       m_rresp,
    input  logic                             m_rlast,
    output logic                             m_awvalid,
    input  logic                             m_awready,
    output logic        [     PAW-1:0]       m_awaddr,
    output logic        [ AXI_IDW-1:0]       m_awid,
    output logic        [         7:0]       m_awlen,
    output logic        [         2:0]       m_awsize,
    output logic        [         1:0]       m_awburst,
    output logic                             m_wvalid,
    input  logic                             m_wready,
    output logic        [  AXI_DW-1:0]       m_wdata,
    output logic        [AXI_DW/8-1:0]       m_wstrb,
    output logic                             m_wlast,
    input  logic                             m_bvalid,
    output logic                             m_bready,
    input  logic        [ AXI_IDW-1:0]       m_bid,
    input  logic        [         1:0]       m_bresp,
    // SRAM macros: see the contract in lv_pkg
    output ic_tag_req_t                      sram_ic_tag_req,
    input  ic_tag_rd_t                       sram_ic_tag_rd,
    output ic_dat_req_t                      sram_ic_dat_req,
    input  ic_dat_rd_t                       sram_ic_dat_rd,
    output dc_tag_req_t [     NLP-1:0]       sram_dc_tag_req,  // [copy]
    input  dc_tag_rd_t  [     NLP-1:0]       sram_dc_tag_rd,
    output dc_dat_req_t [     NLP-1:0]       sram_dc_dat_req,
    input  dc_dat_rd_t  [     NLP-1:0]       sram_dc_dat_rd,
    output stlb_req_t                        sram_stlb_req,
    input  stlb_rd_t                         sram_stlb_rd,
    output btb_req_t                         sram_btb_req,
    input  btb_rd_t                          sram_btb_rd,
    output bht_req_t                         sram_bht_req,
    input  bht_rd_t                          sram_bht_rd,
    output tage_req_t                        sram_tage_req,
    input  tage_rd_t                         sram_tage_rd,
    // commit trace / events (simulation)
    output trace_t      [      DW-1:0]       trace,
    output logic        [      DW-1:0][63:0] trace_wd,
    output logic                             trace_trap,
    output logic                             trace_int,
    output logic                             trace_dbg,        // debug mode is entered at trace_epc
    output logic        [         4:0]       trace_cause,
    output logic        [        63:0]       trace_epc,
    output logic                             trace_st_v,
    output logic        [     PAW-1:0]       trace_st_pa,
    output logic        [         7:0]       trace_st_mask,
    output logic        [        63:0]       trace_st_data,
    output logic        [        11:0]       perf
);
  // ================================================================== globals
  kill_t kill;
  logic  killing;
  redirect_t be_rd, dc_rd, rob_rd;
  vpc_t [RAS_N-1:0] cstk;  // return addresses of the calls that have retired
  bpupd_t bp_upd;
  bptrn_t [NBR-1:0] bp_trn;
  logic [NLP-1:0] cancel;  // the load that entered M1 three cycles ago on this port has no result
  // Its readers are all over the core.  With 4 issues they are too far apart for one register, so each group has a copy:
  // integer queues, memory queue, register state, dispatch, execution, then for each FP pipe its queue and its execution.
  localparam int unsigned CN_M = NIQ, CN_T = NIQ + 1, CN_D = NIQ + 2, CN_X = NIQ + 3, CN_F = NIQ + 4, CN_FX = NIQ + 4 + NFP;
  localparam int unsigned NCN = NIQ + 4 + 2 * NFP;
  logic [NLP-1:0] cancel_n;
  logic [NCN-1:0][NLP-1:0] cnq;
  for (genvar c = 0; c < NCN; c++) begin : g_cn
    if (DW > 2) begin : g_c
      lv_dup #(
          .W(NLP)
      ) u_cn (
          .clk,
          .rst_n,
          .d(cancel_n),
          .q(cnq[c])
      );
    end else begin : g_1
      assign cnq[c] = cancel;
    end
  end
  rob_t rob_head;
  logic rob_head_v;
  assign killing = kill.all | kill.valid;

  logic [1:0] prv;
  vmctx_t ivm, dvm;
  logic fs_off, tvm, tw, tsr, pbmte, int_pend, wfi_wake;
  logic dbg, dbg_step, dbg_rv, rob_stp;
  vpc_t          dbg_rpc;
  logic    [2:0] frm;
  cbe_t          cbe;
  evt_t          hpm_ev;
  ev_fe_t        ev_fe;
  ev_rob_t       ev_rob;
  ev_ls_t        ev_ls;
  ev_dc_t        ev_dcu;
  ev_mm_t        ev_mm;
  ev_bus_t       ev_bus;
  logic    [2:0] ev_st;
  logic fencei, tlb_flush, pmp_upd;
  pmpe_t [PMP_N-1:0] pmp;

  wake_t [  NWK-1:0] wk;  // ALUs, loads (X_LD), long latency (X_LG), FP pipes (X_FP)
  wbus_t [  NWI-1:0] wbi;  // integer write-back registers
  wbus_t [  NWF-1:0] wbf;  // FP write-back registers

  // ================================================================= frontend
  logic im_req, im_ack, im_done, mm_flt, im_fill;
  logic  [26:0] im_vpn;
  logic  [ 4:0] mm_cause;
  tlbe_t        mm_ent;
  logic [DW-1:0] d_v, d_take;
  dec_t [DW-1:0] d_o;
  logic i_arv, i_arr, i_rv, r_err, r_last, ev_ic;
  logic [FBW-1:0] i_arid, i_rid;
  logic [PAW-1:0] i_ara;
  logic [  127:0] r_data;
  lv_frontend u_fe (
      .clk,
      .rst_n,
      .dram_end,
      .be_rd,
      .cstk,
      .dc_rd,
      .bp_upd,
      .bp_trn,
      .prv,
      .vm        (ivm),
      .fs_off,
      .frm,
      .cbe,
      .tvm,
      .tw,
      .tsr,
      .pmp,
      .int_pend,
      .dbg,
      .dbg_prog  (dbg_req.prog),
      .fencei,
      .tlb_flush,
      .mmu_req   (im_req),
      .mmu_vpn   (im_vpn),
      .mmu_ack   (im_ack),
      .mmu_done  (im_done),
      .mmu_flt   (mm_flt),
      .mmu_cause (mm_cause),
      .mmu_fill  (im_fill),
      .mmu_ent   (mm_ent),
      .o_v       (d_v),
      .o_d       (d_o),
      .o_take    (d_take),
      .ar_valid  (i_arv),
      .ar_ready  (i_arr),
      .ar_addr   (i_ara),
      .ar_id     (i_arid),
      .r_valid   (i_rv),
      .r_id      (i_rid),
      .r_data,
      .r_err,
      .r_last,
      .ev_icmiss (ev_ic),
      .ev_fe,
      .ic_tag_req(sram_ic_tag_req),
      .ic_tag_rd (sram_ic_tag_rd),
      .ic_dat_req(sram_ic_dat_req),
      .ic_dat_rd (sram_ic_dat_rd),
      .btb_req   (sram_btb_req),
      .btb_rd    (sram_btb_rd),
      .bht_req   (sram_bht_req),
      .bht_rd    (sram_bht_rd),
      .tage_req  (sram_tage_req),
      .tage_rd   (sram_tage_rd)
  );

  // =================================================== RN: branch check, rename
  logic [DW-1:0] rn_v, rn_take, rn_need, rn_vr, rn_sent, rn_sq, rn_blk, rn_fr;
  dec_t [DW-1:0] rn_d, rn_dx;
  ren_t [DW-1:0]  rn_o;
  redirect_t [DW-1:0] rn_rd;
  bpupd_t [DW-1:0]    rn_up;
  logic ds_rdy, rn_empty;
  // a + b == s without an adder: the carries that s implies must come out of the bits below
  function automatic logic sum_is(input vpc_t a, input vpc_t b, input vpc_t s);
    vpc_t c;
    c = (a & b) | ((a | b) & ~s);  // carry out of each bit, if the sum is s
    return (a ^ b ^ s) == {c[VAW-2:0], 1'b0};
  endfunction
  always_comb begin
    for (int s = 0; s < DW; s++) begin
      vpc_t tj, seq, brpc, tgt;
      logic cond, isret;
      tj                 = rn_d[s].pc + {{8{rn_d[s].imm[31]}}, rn_d[s].imm};
      seq                = rn_d[s].pc + (rn_d[s].rvc ? 40'd2 : 40'd4);
      brpc               = (rn_d[s].rvc | rn_d[s].bogus) ? rn_d[s].pc : rn_d[s].pc + 40'd2;
      cond               = (rn_d[s].fu == FU_BRU) & ~rn_d[s].op[3];
      isret              = (rn_d[s].fu == FU_BRU) & rn_d[s].op[3] & (rn_d[s].ty == BT_RET);
      rn_dx[s]           = rn_d[s];
      rn_need[s]         = 1'b0;
      tgt                = tj;
      rn_rd[s]           = '0;
      rn_rd[s].valid     = 1'b1;
      rn_rd[s].ghr_v     = 1'b1;
      rn_rd[s].ghr       = rn_d[s].bi.ghr;
      rn_rd[s].hb        = hist_mark(rn_d[s].bi.ghr, 1'b0);
      rn_rd[s].ras_v     = 1'b1;
      rn_rd[s].ras_ptr   = rn_d[s].bi.ras_ptr;
      rn_rd[s].ras_top_v = 1'b1;
      rn_rd[s].ras_top   = rn_d[s].bi.ras_top;
      rn_up[s]           = '0;
      rn_up[s].valid     = 1'b1;
      rn_up[s].pc        = brpc;
      rn_up[s].ty        = rn_d[s].ty;
      rn_up[s].way_v     = rn_d[s].bi.btb_hit;
      rn_up[s].way       = rn_d[s].bi.btb_way;
      if (rn_d[s].bogus) begin
        // the predicted end lies inside the instruction: fetch again
        rn_need[s] = 1'b1;
        tgt = rn_d[s].pc;
        rn_rd[s].nopred = 1'b1;
        rn_rd[s].same = 1'b1;
        rn_up[s].inval = 1'b1;
      end else if (rn_d[s].is_jal | (cond & (rn_d[s].bi.taken | rn_d[s].late))) begin
        rn_need[s] = ~rn_d[s].bi.taken | ~sum_is(rn_d[s].pc, {{8{rn_d[s].imm[31]}}, rn_d[s].imm},
                                                 rn_d[s].bi.target);
        rn_dx[s].bi.taken = 1'b1;
        rn_rd[s].ghr = hist_tk(rn_d[s].bi.ghr, brpc, tj);
        rn_rd[s].hb.tk = 1'b1;
        if (rn_d[s].ty == BT_CALL) begin
          rn_rd[s].ras_ptr = rn_d[s].bi.ras_ptr + 1'b1;
          rn_rd[s].ras_top = seq;
        end
      end else if (isret & ~rn_d[s].bi.taken) begin
        rn_need[s] = 1'b1;
        tgt = rn_d[s].bi.ras_top;
        rn_dx[s].bi.taken = 1'b1;
        rn_dx[s].bi.target = tgt;
        rn_rd[s].ghr = hist_tk(rn_d[s].bi.ghr, brpc, tgt);
        rn_rd[s].hb.tk = 1'b1;
        rn_rd[s].ras_ptr = rn_d[s].bi.ras_ptr - 1'b1;
        rn_rd[s].ras_top_v = 1'b0;
      end else if (rn_d[s].bi.taken & (rn_d[s].fu != FU_BRU)) begin
        rn_need[s]     = 1'b1;
        tgt            = seq;
        rn_up[s].inval = 1'b1;  // aliased BTB entry
        rn_rd[s].same  = ~(&brpc[3:1]);
      end
      rn_rd[s].pc     = tgt;
      rn_up[s].target = tgt;
      if (rn_rd[s].same) rn_rd[s].hb = rn_d[s].bi.hb;
      rn_rd[s].tfx =
          tg_fidxs(rn_rd[s].same ? hist_back(rn_d[s].bi.ghr, rn_d[s].bi.hb) : rn_d[s].bi.ghr);
      rn_rd[s].fx = rn_rd[s].tfx;
    end
  end
  // slots behind one that is fetched again or redirects are on the wrong path
  always_comb begin
    logic nd, b;
    nd = 1'b0;
    b  = 1'b0;
    for (int s = 0; s < DW; s++) begin
      rn_vr[s]  = rn_v[s] & ~rn_d[s].bogus;
      rn_blk[s] = nd | b;
      rn_fr[s]  = rn_v[s] & rn_need[s] & ~rn_sent[s] & ~nd;
      nd |= rn_v[s] & rn_need[s];
      b |= rn_v[s] & rn_d[s].bogus;
    end
    for (int s = 0; s < DW; s++) begin
      rn_sq[s] = rn_fr[s] & rn_d[s].bogus;  // fetched again
      for (int k = 0; k < s; k++) rn_sq[s] |= rn_fr[k];
    end
  end
  // The redirect goes out once, in the first cycle of the instruction in RN: it
  // does not wait for rename, so no stall reaches the fetch address.  A backend
  // redirect of the same or the next cycle overrides it.
  // registered; younger instructions are kept out of RN in both cycles
  logic rn_fire;
  assign rn_fire = |rn_fr;
  redirect_t rn_rds;
  bpupd_t    rn_ups;
  always_comb begin
    rn_rds = rn_rd[DW-1];
    rn_ups = rn_up[DW-1];
    for (int s = DW - 1; s >= 0; s--)
    if (rn_fr[s]) begin
      rn_rds = rn_rd[s];
      rn_ups = rn_up[s];
    end
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) dc_rd <= '0;
    else begin
      dc_rd <= rn_rds;
      dc_rd.valid <= rn_fire & ~killing & ~be_rd.valid;
    end

  logic [NBR-1:0] br_v, br_misp;
  logic [NBR-1:0][SNW-1:0] br_snap;
  logic [SNW-1:0]          bk_snap;  // of the mispredicted branch
  logic [DW-1:0] c_v, c_rdv, c_fp, c_ld, c_st;
  logic [DW-1:0][4:0] c_rd;
  logic [DW-1:0][PRW-1:0] c_pd, c_pold, rnc_pd, rnc_po;
  logic [DW-1:0] rnc_v, rnc_fp;
  logic [DW-1:0][4:0] rnc_rd;
  logic rnc_fl, rn_nv, rn_ok;
  logic [DW-1:0] rn_fit;
  logic [DW-1:0][PRW-1:0] rn_ni, rn_nf;
  logic ck_rel;
  logic [SNW-1:0] ck_ix;
  lv_rename u_rn (
      .clk,
      .rst_n,
      .v       (rn_vr),
      .d       (rn_dx),
      .out_rdy (ds_rdy & ~kill.all),
      .blk     (rn_blk),
      .take    (rn_take),
      .fit     (rn_fit),
      .ok      (rn_ok),
      .o       (rn_o),
      .nx_v    (rn_nv),
      .nx_i    (rn_ni),
      .nx_f    (rn_nf),
      .res_v   (br_v),
      .res_snap(br_snap),
      .rec_v   (kill.valid & ~kill.all),
      .rec_snap(bk_snap),
      .flush   (rnc_fl),
      .ck_rel,
      .ck_ix,
      .c_v     (rnc_v),
      .c_fp    (rnc_fp),
      .c_rd    (rnc_rd),
      .c_pd    (rnc_pd),
      .c_pold  (rnc_po)
  );
  // The commit port of rename is registered, and so is the flush that restores the
  // committed state: no instruction can be back in RN that early.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rnc_v  <= '0;
      rnc_fl <= 1'b0;
    end else begin
      rnc_v  <= c_rdv;
      rnc_fl <= kill.all;
    end
  always_ff @(posedge clk) begin
    rnc_fp <= c_fp;
    rnc_rd <= c_rd;
    rnc_pd <= c_pd;
    rnc_po <= c_pold;
  end

  assign rn_empty = (&(~rn_v | rn_fit)) & (rn_ok | ~(|rn_v));  // &(~rn_v | rn_take) with the late rn_ok at the end
  // every redirect flushes the instruction buffer, so what is taken from it in
  // that cycle does not matter
  assign d_take = d_v & {DW{rn_empty}};
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rn_v <= '0;
      rn_sent <= '0;
    end else if (killing | be_rd.valid) begin
      rn_v <= '0;
      rn_sent <= '0;
    end else if (rn_empty & ~rn_fire & ~dc_rd.valid) begin
      rn_v <= d_v;
      rn_sent <= '0;
    end else begin
      rn_v <= rn_v & ~rn_take & ~rn_sq;
      rn_sent <= rn_sent | rn_fr;
    end
  always_ff @(posedge clk) if (rn_empty) rn_d <= d_o;

  // ============================================================= DS: dispatch
  logic [DW-1:0] ds_v, dp_go, cgo;  // cgo: dp_go without killing
  ren_t [DW-1:0] ds;
  // A mispredicted branch (kill.valid) is late and stays out of ds_rdy, and with it out of what RN takes and what leaves the
  // decode queue: in that cycle DS and RN become empty, rename goes back to a checkpoint, and the redirect empties the queue.
  // The group leaves when each kind of instruction finds room for all it has: from a copy of ds_v that stands near the rename,
  // while cgo stands near the queues.
  logic [DW-1:0] ds_vn, ds_vr;
  assign ds_vn = killing ? '0 : ds_rdy ? rn_take : ds_v & ~dp_go;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ds_v <= '0;
    else ds_v <= ds_vn;
  lv_dup #(
      .W(DW)
  ) u_dsv (
      .clk,
      .rst_n,
      .d(ds_vn),
      .q(ds_vr)
  );
  always_ff @(posedge clk) if (ds_rdy) ds <= rn_o;
  // steering classes, decoded ahead
  // sys, br, md: only queues with this unit; any: every integer queue; f: FP queues, one-hot
  typedef struct packed {
    logic ld, st, none, sys, br, md, any, m;
    logic [NFP-1:0] f;
  } dcl_t;
  dcl_t [DW-1:0] dc;
  logic [DW-1:0] stf_n;  // FP queue 1
  always_ff @(posedge clk)
    if (ds_rdy)
      for (int s = 0; s < DW; s++) begin
        fu_e fu;
        fu = rn_o[s].d.fu;
        dc[s].ld   <= (fu == FU_LD);
        dc[s].st   <= (fu == FU_ST) | (fu == FU_AMO) | (fu == FU_FENCE);
        dc[s].none <= (fu == FU_NONE) | (fu == FU_FENCE);
        dc[s].sys  <= (fu == FU_CSR) | (fu == FU_SYS);
        dc[s].br   <= (fu == FU_BRU) | ((fu == FU_ALU) & rn_o[s].d.use_pc);
        dc[s].md   <= (fu == FU_MUL) | (fu == FU_DIV);
        dc[s].any  <= (fu == FU_ALU) & ~rn_o[s].d.use_pc;
        dc[s].m    <= (fu == FU_LD) | (fu == FU_ST) | (fu == FU_AMO);
        for (int n = 0; n < NFP; n++) dc[s].f[n] <= (fu == FU_FP) & (stf_n[s] == (n != 0));
      end

  // physical register state
  //   *_rdy/_ldv : value available for issue (speculative on load hits)
  //   *_wr       : value present in the register file
  logic [NPI-1:0] irdy, irdy_n, iwr, iwr_n;
  logic [NPF-1:0] frdy, frdy_n, fwr, fwr_n;
  logic [NPI-1:0][LDVW-1:0] ildv, ildv_n;
  logic [NPF-1:0][LDVW-1:0] fldv, fldv_n;
  // The table is written from registered wakeups, which keeps 160 comparators off
  // the select-wakeup loop; dispatch looks at the table and at both generations.
  wake_t [NWK-1:0] wkq;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) wkq <= '0;
    else for (int k = 0; k < NWK; k++) wkq[k] <= wk[k];
  function automatic logic [LDVW:0] wk_age(
      input wake_t w, input logic [NLP-1:0] can_l
  );  // {ready, ldv} one cycle on
    return ldv_hit(w.ldv, can_l) ? '0 : {1'b1, ldv_age(w.ldv)};
  endfunction
  // at most one wakeup of a cycle has a given tag, so the matches are ORed
  always_comb begin
    logic          h;
    logic [LDVW:0] x;
    for (int i = 0; i < NPI; i++) begin
      irdy_n[i] = irdy[i];
      ildv_n[i] = ldv_age(ildv[i]);
      iwr_n[i]  = iwr[i];
      if (ldv_hit(ildv[i], cnq[CN_T])) begin
        irdy_n[i] = 1'b0;
        ildv_n[i] = '0;
      end
      h = 1'b0;
      x = '0;
      for (int k = 0; k < NWK; k++)
      if (wkq[k].v && wkq[k].tag == {1'b0, PRW'(i)}) begin
        h = 1'b1;
        x |= wk_age(wkq[k], cnq[CN_T]);
      end
      if (h) {irdy_n[i], ildv_n[i]} = x;
      for (int k = 0; k < NWI; k++) if (wbi[k].v && wbi[k].p == PRW'(i)) iwr_n[i] = 1'b1;
    end
    irdy_n[0] = 1'b1;
    ildv_n[0] = '0;
    iwr_n[0]  = 1'b1;
    for (int i = 0; i < NPF; i++) begin
      frdy_n[i] = frdy[i];
      fldv_n[i] = ldv_age(fldv[i]);
      fwr_n[i]  = fwr[i];
      if (ldv_hit(fldv[i], cnq[CN_T])) begin
        frdy_n[i] = 1'b0;
        fldv_n[i] = '0;
      end
      h = 1'b0;
      x = '0;
      for (int k = 0; k < NWK; k++)
      if (wkq[k].v && wkq[k].tag == {1'b1, PRW'(i)}) begin
        h = 1'b1;
        x |= wk_age(wkq[k], cnq[CN_T]);
      end
      if (h) {frdy_n[i], fldv_n[i]} = x;
      for (int k = 0; k < NWF; k++) if (wbf[k].v && wbf[k].p == PRW'(i)) fwr_n[i] = 1'b1;
    end
  end
  localparam int unsigned IPW = $clog2(NPI);
  localparam int unsigned FPW = $clog2(NPF);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      irdy <= '1;
      frdy <= '1;
      iwr  <= '1;
      fwr  <= '1;
      ildv <= '0;
      fldv <= '0;
    end else begin
      irdy <= irdy_n;
      frdy <= frdy_n;
      iwr  <= iwr_n;
      fwr  <= fwr_n;
      ildv <= ildv_n;
      fldv <= fldv_n;
      // The next free registers are cleared in every cycle, whether rename takes them or not: nobody reads a free register.
      // So the late decision of rename stays out of these tables.
      if (rn_nv)
        for (int s = 0; s < DW; s++) begin
          irdy[rn_ni[s][IPW-1:0]] <= 1'b0;
          iwr[rn_ni[s][IPW-1:0]]  <= 1'b0;
          ildv[rn_ni[s][IPW-1:0]] <= '0;
          frdy[rn_nf[s][FPW-1:0]] <= 1'b0;
          fwr[rn_nf[s][FPW-1:0]]  <= 1'b0;
          fldv[rn_nf[s][FPW-1:0]] <= '0;
        end
    end
  end
  // The single-cycle wakeups of the integer queues come out of the selection.  Dispatch does
  // not wait for them: it compares its tags with all entries of these queues
  // while the selection is running and then only combines the result with the grants.
  logic  [NIQ-1:0][IQ_INT_N-1:0]           qg;
  intp_t [NIQ-1:0][IQ_INT_N-1:0]           qp;
  logic  [NIQ-1:0][IQ_INT_N-1:0][LDVW-1:0] ql;
  function automatic logic [LDVW:0] ent_hit(
      input ptag_t t, input logic [IQ_INT_N-1:0] g, input intp_t [IQ_INT_N-1:0] p,
      input logic [IQ_INT_N-1:0][LDVW-1:0] l, input logic bru);
    logic [LDVW:0] x;
    x = '0;
    for (int i = 0; i < IQ_INT_N; i++)
    if (p[i].rd_v && (p[i].fu == FU_ALU || (bru && p[i].fu == FU_BRU)) && {1'b0, p[i].pd} == t)
      x |= {(LDVW + 1) {g[i]}} & {1'b1, ldv_age(l[i])};
    return x;
  endfunction
  function automatic logic [LDVW:0] ent_all(input ptag_t t, input logic [NIQ-1:0][IQ_INT_N-1:0] g,
                                            input intp_t [NIQ-1:0][IQ_INT_N-1:0] p,
                                            input logic [NIQ-1:0][IQ_INT_N-1:0][LDVW-1:0] l);
    ent_all = '0;
    for (int k = 0; k < NIQ; k++) ent_all |= ent_hit(t, g[k], p[k], l[k], k < NBR);
  endfunction
  // State of a source in the next cycle: {ready, ldv}.  The table is read with the
  // registered tag; wakeups of the last and of this cycle are compared directly.
  // e: wakeups by the integer queues, see ent_all.
  function automatic logic [LDVW:0] tag_state(
      input ptag_t t, input logic r, input logic [LDVW-1:0] l, input wake_t [NWK-1:0] w,
      input wake_t [NWK-1:0] wq, input logic [NLP-1:0] can_l, input logic [LDVW:0] e);
    logic [LDVW:0] x, xq;
    logic h, hq;
    logic [LDVW-1:0] hl;
    x  = ldv_hit(l, can_l) ? '0 : {r, ldv_age(l)};
    hq = 1'b0;
    xq = '0;
    for (int k = 0; k < NWK; k++)
    if (wq[k].v && wq[k].tag == t) begin
      hq = 1'b1;
      xq |= wk_age(wq[k], can_l);
    end
    if (hq) x = xq;
    {h, hl} = e;  // at most one source has a given tag
    for (int k = NIQ; k < NWK; k++)
    if (w[k].v && w[k].tag == t) begin
      h = 1'b1;
      hl |= w[k].ldv;
    end
    if (h) x = {1'b1, hl};
    if (t == '0) x = {1'b1, LDVW'(0)};
    return x;
  endfunction

  // steering and resource checks
  localparam logic [2:0] Q_NONE = 3'd7, Q_M = 3'd4, Q_F = 3'd5;  // 0 .. NIQ-1: integer queues; Q_F + 1: the second FP queue
  typedef logic [DW-1:0] dcnt_t;  // [k]: exactly k
  function automatic logic fits(
      input logic [DW-1:0] v, input logic [DW-1:0] room
  );  // room[n]: for n + 1; is there room for all of v?
    logic [DW-1:0] n;  // [i]: more than i of them
    n = '0;
    for (int k = 0; k < DW; k++) if (v[k]) n = (n << 1) | DW'(1);
    return &(~n | room);
  endfunction
  function automatic dcnt_t n_older(input logic [DW-1:0] v,
                                    input int unsigned s);  // how many of v are older than slot s
    dcnt_t c;
    n_older = DW'(1);
    for (int unsigned k = 0; k < DW; k++)
    if (k < s) begin
      c = n_older << 1;
      n_older = v[k] ? c : n_older;
    end
  endfunction
  logic [DW-1:0][2:0] q, stq;
  logic [DW-1:0][NIQ-1:0] sto;  // stq, one-hot
  logic [DW-1:0] isld, isst, can, done0;
  logic [DW-1:0] rrdy, lrdy, srdy, mfree;  // room for one, two ...
  logic [NFP-1:0][DW-1:0] ffree;
  logic [NFP-1:0][$clog2(IQ_FP_N+1)-1:0] occf;
  logic [NIQ-1:0][DW-1:0] ifree;
  logic [NIQ-1:0][$clog2(IQ_INT_N+1)-1:0] occ;
  rob_t [DW-1:0] dp_rob;
  lqt_t [DW-1:0] dp_lq;
  sqt_t [DW-1:0] dp_sq;
  logic [DW-1:0] dp_dep;
  logic [DW-1:0][SQ_W-1:0] dp_dlo, dp_dhi;
  // Which integer queue: every instruction of a group gets another one if possible, those that can go anywhere the emptiest.
  if (NIQ == 1) begin : g_st1
    assign stq = '0;
    assign sto = '1;
  end else if (NIQ == 2) begin : g_st2
    logic pref;  // which queue was emptier in the last cycle
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) pref <= 1'b0;
      else pref <= (occ[0] > occ[1]);
    always_comb begin
      logic f0, f1;  // only queue 0, 1
      for (int s = 0; s < 2; s++) stq[s] = dc[s].md ? 3'd1 : 3'd0;
      f0 = dc[1].sys | dc[1].br;
      f1 = dc[1].md;
      if (dc[0].any) stq[0] = (ds_v[1] & f0) ? 3'd1 : (ds_v[1] & f1) ? 3'd0 : {2'b00, pref};
      f0 = ds_v[0] & (dc[0].any | dc[0].sys | dc[0].br | dc[0].md);  // slot 0 uses an integer queue
      if (dc[1].any) stq[1] = f0 ? {2'b00, ~stq[0][0]} : {2'b00, pref};
      for (int s = 0; s < 2; s++) sto[s] = {stq[s][0], ~stq[s][0]};
    end
  end else begin : g_st4
    // Chosen one stage ahead, in the cycle of the rename.  rk: the queues, the emptiest first (one cycle old), one-hot
    // Instructions with a fixed queue come first, branches take queues 0 and 1 in turn; the others get the queues that are left,
    // the emptiest first, and then the emptiest of all.
    logic [3:0][3:0] rk;
    logic bq0;  // the emptier one of queues 0 and 1
    logic [DW-1:0][NIQ-1:0] st_n;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        rk  <= {4'b1000, 4'b0100, 4'b0010, 4'b0001};
        bq0 <= 1'b0;
      end else begin
        logic [3:0][3:0] le;  // [a][b]: b is emptier than a; ties: the higher number first, it has fewer special instructions
        for (int a = 0; a < 4; a++)
        for (int b = 0; b < 4; b++)
        le[a][b] = (a != b) && ((occ[b] < occ[a]) || ((occ[b] == occ[a]) && (b > a)));
        for (int n = 0; n < 4; n++) for (int a = 0; a < 4; a++) rk[n][a] <= $countones(le[a]) == n;
        bq0 <= le[0][1];
      end
    logic [DW-1:0] sy, br, md, an;
    logic [3:0] u, fr;  // queues with a fixed instruction; ranks that are left
    always_comb begin
      logic b1, b2;  // one branch, two of them
      dcnt_t [DW-1:0] ac;
      dcnt_t [4:0] fc;
      for (int s = 0; s < DW; s++) begin
        fu_e fu;
        fu = rn_d[s].fu;
        sy[s] = rn_vr[s] & ((fu == FU_CSR) | (fu == FU_SYS));
        md[s] = rn_vr[s] & ((fu == FU_MUL) | (fu == FU_DIV));
        br[s] = rn_vr[s] & ((fu == FU_BRU) | ((fu == FU_ALU) & rn_d[s].use_pc));
        an[s] = rn_vr[s] & (fu == FU_ALU) & ~rn_d[s].use_pc;
      end
      b1 = |br;
      b2 = 1'b0;
      for (int s = 1; s < DW; s++) b2 |= br[s] & (|(br & DW'((1 << s) - 1)));
      u = '0;
      u[0] = (|sy) | b2 | (b1 & ~bq0);
      u[1] = b2 | (b1 & bq0);
      u[QMD] |= |md;
      for (int k = 0; k < 4; k++) fr[k] = ~(|(rk[k] & u));
      for (int unsigned k = 0; k < 5; k++) fc[k] = n_older(fr, k);
      for (int unsigned s = 0; s < DW; s++) ac[s] = n_older(an, s);
      st_n = '0;
      for (int s = 0; s < DW; s++) begin
        logic x;  // no queue left
        st_n[s][0] = sy[s] | (br[s] & (bq0 == ^(br & DW'((1 << s) - 1))));
        st_n[s][1] = br[s] & (bq0 != ^(br & DW'((1 << s) - 1)));
        st_n[s][QMD] |= md[s];
        x = 1'b1;
        for (int k = 0; k < 4; k++) begin
          logic y;
          y = fr[k] & (|(fc[k] & ac[s]));  // as many ranks are free before this one as such instructions are older
          x &= ~y;
          st_n[s] |= {4{an[s] & y}} & rk[k];
        end
        st_n[s] |= {4{an[s] & x}} & rk[0];
      end
    end
    always_ff @(posedge clk) if (ds_rdy) sto <= st_n;
    always_comb
      for (int s = 0; s < DW; s++) stq[s] = {1'b0, sto[s][3] | sto[s][2], sto[s][3] | sto[s][1]};
  end
  // Which FP queue, also one stage ahead: operations of fp_any take turns, beginning with the queue that is clearly emptier, or
  // else with the one after the last; all others go to queue 0.
  if (NFP == 1) begin : g_sf1
    assign stf_n = '0;
  end else begin : g_sf2
    logic e0, e1, nx, p, fx;  // queue 0, 1 is emptier by two or more; the next one; the first one of this group; some need queue 0
    logic [DW-1:0] an;
    localparam int unsigned OW = $clog2(IQ_FP_N + 1) + 1;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        e0 <= 1'b0;
        e1 <= 1'b0;
        nx <= 1'b0;
      end else begin
        e0 <= OW'(occf[1]) > OW'(occf[0]) + 1'b1;
        e1 <= OW'(occf[0]) > OW'(occf[1]) + 1'b1;
        if (ds_rdy) nx <= p ^ (^an);
      end
    always_comb begin
      fx = 1'b0;
      for (int s = 0; s < DW; s++) begin
        logic f;
        f = rn_vr[s] & (rn_d[s].fu == FU_FP);
        an[s] = f & fp_any(rn_d[s].op, rn_d[s].rd_fp, rn_d[s].rs1_v & ~rn_d[s].rs1_fp);
        fx |= f & ~an[s];
      end
      p = e1 | (~e0 & (nx | fx));
      for (int s = 0; s < DW; s++) stf_n[s] = an[s] & (p ^ (^(an & DW'((1 << s) - 1))));
    end
  end
  // Slot s needs room behind the older ones of its group; they all go before it or with it.  Everything except killing comes
  // from registers, and the slots do not wait for each other.
  localparam int unsigned NQ = NIQ + 1 + NFP;  // integer queues, memory, FP
  logic [NQ-1:0][DW-1:0] qs;  // slots for this queue
  always_comb begin
    for (int s = 0; s < DW; s++) begin
      logic iq;
      isld[s] = dc[s].ld;
      isst[s] = dc[s].st;
      done0[s] = dc[s].none;
      iq = dc[s].sys | dc[s].br | dc[s].md | dc[s].any;
      q[s] = iq ? stq[s] : dc[s].m ? Q_M : dc[s].f[0] ? Q_F : (|dc[s].f) ? Q_F + 3'd1 : Q_NONE;
      for (int k = 0; k < NIQ; k++) qs[k][s] = ds_v[s] & iq & sto[s][k];
      qs[NIQ][s]   = ds_v[s] & dc[s].m;
      for (int n = 0; n < NFP; n++) qs[NIQ+1+n][s] = ds_v[s] & dc[s].f[n];
    end
    for (int unsigned s = 0; s < DW; s++) begin
      can[s] = |(n_older(ds_v, s) & rrdy);
      can[s] &= ~isld[s] | (|(n_older(ds_v & isld, s) & lrdy));
      can[s] &= ~isst[s] | (|(n_older(ds_v & isst, s) & srdy));
      for (int k = 0; k < NIQ; k++) can[s] &= ~qs[k][s] | (|(n_older(qs[k], s) & ifree[k]));
      can[s] &= ~qs[NIQ][s] | (|(n_older(qs[NIQ], s) & mfree));
      for (int n = 0; n < NFP; n++) can[s] &= ~qs[NIQ+1+n][s] | (|(n_older(qs[NIQ+1+n], s) & ffree[n]));
    end
    ds_rdy = fits(ds_vr, rrdy) & fits(ds_vr & isld, lrdy) & fits(ds_vr & isst, srdy);
    for (int k = 0; k < NIQ; k++) begin
      logic [DW-1:0] c;
      for (int s = 0; s < DW; s++)
      c[s] = ds_vr[s] & (dc[s].sys | dc[s].br | dc[s].md | dc[s].any) & sto[s][k];
      ds_rdy &= fits(c, ifree[k]);
    end
    begin
      logic [DW-1:0] m, f;
      for (int s = 0; s < DW; s++) m[s] = ds_vr[s] & dc[s].m;
      ds_rdy &= fits(m, mfree);
      for (int n = 0; n < NFP; n++) begin
        for (int s = 0; s < DW; s++) f[s] = ds_vr[s] & dc[s].f[n];
        ds_rdy &= fits(f, ffree[n]);
      end
    end
    for (int s = 0; s < DW; s++) begin
      cgo[s] = ds_v[s];
      for (int k = 0; k <= s; k++) cgo[s] &= can[k] | ~ds_v[k];
      dp_go[s] = cgo[s] & ~killing;
    end
  end

  // queue entries
  ptag_t [DW-1:0] t1, t2, t3, td;
  intp_t [DW-1:0] pi;
  memp_t [DW-1:0] pm;
  fpp_t  [DW-1:0] pf;
  logic [DW-1:0][2:0] cl_i, cl_m, cl_f;
  logic [DW-1:0] hd_i;
  ptag_t [DW-1:0][1:0] ti;
  ptag_t [DW-1:0][0:0] tm;
  ptag_t [DW-1:0][2:0] tf;
  logic [DW-1:0][1:0] ri;
  logic [DW-1:0][0:0] rm;
  logic [DW-1:0][2:0] rf, ff;  // ff, lff: for the FP queue
  logic [DW-1:0][1:0][LDVW-1:0] li;
  logic [DW-1:0][0:0][LDVW-1:0] lm;
  logic [DW-1:0][2:0][LDVW-1:0] lf, lff;
  always_comb
    for (int s = 0; s < DW; s++) begin
      t1[s] = ds[s].d.rs1_v ? {ds[s].d.rs1_fp, ds[s].ps1} : '0;
      t2[s] = ds[s].d.rs2_v ? {ds[s].d.rs2_fp, ds[s].ps2} : '0;
      t3[s] = ds[s].d.rs3_v ? {1'b1, ds[s].ps3} : '0;
      td[s] = t2[s];
      ti[s] = {t2[s], t1[s]};
      tm[s] = t1[s];
      tf[s] = {t3[s], t2[s], t1[s]};
      for (int k = 0; k < 3; k++) begin
        logic            r;
        logic [LDVW-1:0] l;
        r = tf[s][k][PRW] ? frdy[tf[s][k][FPW-1:0]] : irdy[tf[s][k][IPW-1:0]];
        l = tf[s][k][PRW] ? fldv[tf[s][k][FPW-1:0]] : ildv[tf[s][k][IPW-1:0]];
        {rf[s][k], lf[s][k]} =
            tag_state(tf[s][k], r, l, wk, wkq, cnq[CN_D], ent_all(tf[s][k], qg, qp, ql));
        {ff[s][k], lff[s][k]} = tag_state(tf[s][k], r, l, wk, wkq, cnq[CN_D], '0);
      end
      for (int k = 0; k < 2; k++) begin
        ri[s][k] = rf[s][k];
        li[s][k] = lf[s][k];
      end
      rm[s][0] = rf[s][0];
      lm[s][0] = lf[s][0];
      pi[s] = '{
          fu: ds[s].d.fu,
          op: ds[s].d.op,
          w: ds[s].d.w,
          use_imm: ds[s].d.use_imm,
          use_pc: ds[s].d.use_pc,
          imm: ds[s].d.imm,
          pc: ds[s].d.pc,
          rvc: ds[s].d.rvc,
          snap: ds[s].snap,
          rd_v: ds[s].d.rd_v,
          pd: ds[s].pd
      };
      pm[s] = '{
          fu: ds[s].d.fu,
          op: ds[s].d.op,
          w: ds[s].d.w,
          imm: ds[s].d.imm[11:0],
          rd_v: ds[s].d.rd_v,
          rd_fp: ds[s].d.rd_fp,
          pd: ds[s].pd,
          lq: dp_lq[s],
          sq: dp_sq[s],
          dep: dp_dep[s],
          dlo: dp_dlo[s],
          dhi: dp_dhi[s]
      };
      // destination x0: ds.pd is a register that a later instruction will get; 0 is never written
      pf[s] = '{
          op: ds[s].d.op,
          fmt: ds[s].d.fmt,
          fmt2: ds[s].d.fmt2,
          rm: ds[s].d.rm,
          rd_fp: ds[s].d.rd_fp,
          pd: ds[s].pd & {PRW{ds[s].d.rd_v}},
          lat: '0
      };
      for (int k = 2; k <= FP_LAT_MAX; k++)
      pf[s].lat[k] = fp_latency(fp_class(ds[s].d.op), ds[s].d.fmt) == 4'(k);
      hd_i[s] = (ds[s].d.fu == FU_CSR) | (ds[s].d.fu == FU_SYS);
      cl_i[s] = (ds[s].d.fu == FU_DIV) ? 3'd1 : 3'd0;
      cl_m[s] = isld[s] ? 3'd1 : 3'd0;
      cl_f[s] = {fp_class(ds[s].d.op), ds[s].d.fmt};
    end

  // ============================================================= issue queues
  logic sm_ld;
  logic [NFP-1:0] sf_v;
  logic [NIQ-1:0] s_v, s_w, cls1_u;
  logic [NMP-1:0] sm_v, sm_w_u;
  intp_t [ NIQ-1:0]           s_p;
  memp_t [ NMP-1:0]           sm_p;
  fpp_t  [ NFP-1:0]           sf_p;
  rob_t  [ NFP-1:0]           sf_r;
  rob_t  [ NIQ-1:0]           s_r;
  rob_t  [ NMP-1:0]           sm_r;
  ptag_t [ NIQ-1:0][     1:0] s_t;
  ptag_t [ NMP-1:0][     0:0] sm_t;
  ptag_t [ NFP-1:0][     2:0] sf_t;
  logic  [ NFP-1:0][LDVW-1:0] sf_l;
  logic  [ NIQ-1:0][LDVW-1:0] s_l;
  logic  [ NMP-1:0][LDVW-1:0] sm_l;
  logic div_block, iq_ldblock;
  logic [NMP-1:0] iq_stall;
  logic        fen_wait;     // a fence also orders CSR reads after stores to devices, so these wait in the queue
  logic [NFP-1:0][7:0] fp_block;
  logic [NIQ-1:0][DW-1:0] en_i;
  logic [DW-1:0] en_m;
  logic [NFP-1:0][DW-1:0] en_f;
  always_comb
    for (int s = 0; s < DW; s++) begin
      for (int k = 0; k < NIQ; k++) en_i[k][s] = dp_go[s] & qs[k][s];
      en_m[s] = dp_go[s] & qs[NIQ][s];
      for (int n = 0; n < NFP; n++) en_f[n][s] = dp_go[s] & qs[NIQ+1+n][s];
    end
  // In-order issue (OOO = 0).  Each queue offers what it could issue and names the oldest entry that has to wait.  An offer
  // is taken if nothing older waits and if it is among the DW oldest ones.
  localparam int unsigned NOF = NIQ + NMP + NFP;  // offers: integer queues, memory queue, FP queues
  logic [NOF-1:0] of_c, of_go;
  rob_t [NOF-1:0] of_d;
  logic [NOF-1:0][LDVW-1:0] of_l, of_lx;
  logic [NQ-1:0] wt_v;
  rob_t [NQ-1:0] wt_d;
  if (!OOO) begin : g_io
    logic [LDVW-1:0] gl, gl_n;  // unconfirmed loads that an issued instruction depends on
    always_comb begin
      gl_n = ldv_age(gl);
      for (int c = 0; c < NOF; c++) begin
        int unsigned n;
        n        = 0;
        of_go[c] = of_c[c] & ~ldv_hit(gl, cancel);  // something older has to start again
        of_lx[c] = gl;
        for (int k = 0; k < NQ; k++) if (wt_v[k] && wt_d[k] < of_d[c]) of_go[c] = 1'b0;
        for (int k = 0; k < NOF; k++)
        if (of_c[k] && of_d[k] < of_d[c]) begin
          n = n + 1;
          of_lx[c] |= of_l[k];
        end
        if (n >= DW) of_go[c] = 1'b0;
        if (of_go[c]) gl_n |= ldv_age(of_l[c]);
      end
    end
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) gl <= '0;
      else gl <= gl_n;
  end else begin : g_ooo
    assign of_go = '0;
    assign of_lx = '0;
  end
  for (genvar k = 0; k < NIQ; k++) begin : g_iq
    localparam bit MD = k == QMD;  // class 1: divisions
    lv_iq #(
        .N(IQ_INT_N),
        .NSRC(2),
        .PW($bits(intp_t)),
        .CB(MD),
        .C1(MD),
        .NE(IQ_INT_E)
    ) u_q (
        .clk,
        .rst_n,
        .kill,
        .free     (ifree[k]),
        .occ      (occ[k]),
        .enq_c    (qs[k]),
        .enq_v    (en_i[k]),
        .enq_pl   (pi),
        .enq_rob  (dp_rob),
        .enq_cls  (cl_i),
        .enq_head ((k == 0) ? hd_i : '0),
        .enq_tag  (ti),
        .enq_rdy  (ri),
        .enq_ldv  (li),
        .wk,
        .cancel   (cnq[k]),
        .rob_head,
        .head_wait((k == 0) & (fen_wait | rob_stp)),
        .stall    (1'b0),
        .stall_x  (1'b0),
        .cls_block({6'd0, MD & div_block, 1'b0}),
        .iss_v    (s_v[k]),
        .iss_w    (s_w[k]),
        .cls1_e   (cls1_u[k]),
        .iss_pl   (s_p[k]),
        .iss_rob  (s_r[k]),
        .iss_tag  (s_t[k]),
        .iss_ldv  (s_l[k]),
        .ent_g    (qg[k]),
        .ent_pl   (qp[k]),
        .ent_ldv  (ql[k]),
        .io_c     (of_c[k]),
        .io_d     (of_d[k]),
        .io_l     (of_l[k]),
        .io_bv    (wt_v[k]),
        .io_bd    (wt_d[k]),
        .io_go    (of_go[k]),
        .io_lx    (of_lx[k])
    );
  end
  logic [IQ_MEM_N-1:0] gm_u;
  memp_t [IQ_MEM_N-1:0] epm_u;
  logic [IQ_MEM_N-1:0][LDVW-1:0] elm_u;
  logic [$clog2(IQ_MEM_N+1)-1:0] occm_u;
  lv_iq #(
      .N(IQ_MEM_N),
      .NSRC(1),
      .PW($bits(memp_t)),
      .C1(1'b1),
      .NI(NMP),
      .SX(NSP != 0),
      .NE(IQ_MEM_E)
  ) u_iqm (
      .clk,
      .rst_n,
      .kill,
      .free     (mfree),
      .occ      (occm_u),
      .enq_c    (qs[NIQ]),
      .enq_v    (en_m),
      .enq_pl   (pm),
      .enq_rob  (dp_rob),
      .enq_cls  (cl_m),
      .enq_head ('0),
      .enq_tag  (tm),
      .enq_rdy  (rm),
      .enq_ldv  (lm),
      .wk,
      .cancel   (cnq[CN_M]),
      .rob_head,
      .head_wait(1'b0),
      .stall    (iq_stall[0]),
      .stall_x  (iq_stall[SP]),
      .cls_block({6'd0, iq_ldblock, 1'b0}),
      .iss_v    (sm_v),
      .iss_w    (sm_w_u),
      .cls1_e   (sm_ld),
      .iss_pl   (sm_p),
      .iss_rob  (sm_r),
      .iss_tag  (sm_t),
      .iss_ldv  (sm_l),
      .ent_g    (gm_u),
      .ent_pl   (epm_u),
      .ent_ldv  (elm_u),
      .io_c     (of_c[NIQ+:NMP]),
      .io_d     (of_d[NIQ+:NMP]),
      .io_l     (of_l[NIQ+:NMP]),
      .io_bv    (wt_v[NIQ]),
      .io_bd    (wt_d[NIQ]),
      .io_go    (of_go[NIQ+:NMP]),
      .io_lx    (of_lx[NIQ+:NMP])
  );
  // Integer operands of FP operations are rare: the FP queues hear of results of the
  // integer queues one cycle later and stay out of their select-to-wakeup path.
  wake_t [NWK-1:0] wkf;
  always_comb begin
    wkf = wk;
    for (int k = 0; k < NIQ; k++) begin
      wkf[k].tag             = wkq[k].tag;
      {wkf[k].v, wkf[k].ldv} = wk_age(wkq[k], cnq[CN_F]);
      wkf[k].v               = wkf[k].v & wkq[k].v;
    end
  end
  for (genvar n = 0; n < NFP; n++) begin : g_iqf
    logic w_u, c1_u;
    logic [IQ_FP_N-1:0] g_u;
    fpp_t [IQ_FP_N-1:0] p_u;
    logic [IQ_FP_N-1:0][LDVW-1:0] l_u;
    lv_iq #(
        .N(IQ_FP_N),
        .NSRC(3),
        .PW($bits(fpp_t)),
        .NE(IQ_FP_E)
    ) u_q (
        .clk,
        .rst_n,
        .kill,
        .free     (ffree[n]),
        .occ      (occf[n]),
        .enq_c    (qs[NIQ+1+n]),
        .enq_v    (en_f[n]),
        .enq_pl   (pf),
        .enq_rob  (dp_rob),
        .enq_cls  (cl_f),
        .enq_head ('0),
        .enq_tag  (tf),
        .enq_rdy  (ff),
        .enq_ldv  (lff),
        .wk       (wkf),
        .cancel   (cnq[CN_F+n]),
        .rob_head,
        .head_wait(1'b0),
        .stall    (1'b0),
        .stall_x  (1'b0),
        .cls_block(fp_block[n]),
        .iss_v    (sf_v[n]),
        .iss_w    (w_u),
        .cls1_e   (c1_u),
        .iss_pl   (sf_p[n]),
        .iss_rob  (sf_r[n]),
        .iss_tag  (sf_t[n]),
        .iss_ldv  (sf_l[n]),
        .ent_g    (g_u),
        .ent_pl   (p_u),
        .ent_ldv  (l_u),
        .io_c     (of_c[NIQ+NMP+n]),
        .io_d     (of_d[NIQ+NMP+n]),
        .io_l     (of_l[NIQ+NMP+n]),
        .io_bv    (wt_v[NIQ+1+n]),
        .io_bd    (wt_d[NIQ+1+n]),
        .io_go    (of_go[NIQ+NMP+n]),
        .io_lx    (of_lx[NIQ+NMP+n])
    );
  end

  // single-cycle results are announced at selection
  for (genvar k = 0; k < NIQ; k++) begin : g_wka
    assign wk[k] = '{
            v: s_w[k] & s_p[k].rd_v & (s_p[k].fu == FU_ALU | (k < NBR & s_p[k].fu == FU_BRU)),
            tag: {1'b0, s_p[k].pd},
            ldv: ldv_age(s_l[k])
        };
  end

  // ================================================================ RR stage
  logic  [ NFP-1:0]           rf_v;
  logic  [ NIQ-1:0]           r_v;
  logic  [ NMP-1:0]           rm_v;
  intp_t [ NIQ-1:0]           r_p;
  memp_t [ NMP-1:0]           rm_p;
  fpp_t  [ NFP-1:0]           rf_p;
  rob_t  [ NFP-1:0]           rf_r;
  rob_t  [ NIQ-1:0]           r_r;
  rob_t  [ NMP-1:0]           rm_r;
  ptag_t [ NIQ-1:0][     1:0] r_t;
  ptag_t [ NMP-1:0]           rm_t;
  ptag_t [ NFP-1:0][     2:0] rf_t;
  logic  [ NFP-1:0][LDVW-1:0] rf_l;
  logic  [ NIQ-1:0][LDVW-1:0] r_l;
  logic  [ NMP-1:0][LDVW-1:0] rm_l;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      r_v  <= '0;
      rm_v <= '0;
      rf_v <= '0;
      r_l  <= '0;
      rm_l <= '0;
      rf_l <= '0;
    end else begin
      r_v  <= s_v;
      rm_v <= sm_v;
      rf_v <= sf_v;
      for (int n = 0; n < NFP; n++) rf_l[n] <= ldv_age(sf_l[n]);
      for (int k = 0; k < NIQ; k++) r_l[k] <= ldv_age(s_l[k]);
      for (int p = 0; p < NMP; p++) rm_l[p] <= ldv_age(sm_l[p]);
    end
  always_ff @(posedge clk) begin
    r_p  <= s_p;
    r_r  <= s_r;
    r_t  <= s_t;
    rm_p <= sm_p;
    rm_r <= sm_r;
    rm_t <= sm_t;
    rf_p <= sf_p;
    rf_r <= sf_r;
    rf_t <= sf_t;
  end
  function automatic logic live(input logic v, input kill_t k, input rob_t r,
                                input logic [NLP-1:0] cn, input logic [LDVW-1:0] l);
    return v & ~is_killed(k, r) & ~ldv_hit(l, cn);
  endfunction

  ptag_t std_tag;
  // integer read ports: two for each ALU, one for each address, store data, integer operand of FP pipe 0
  localparam int unsigned NRI  = 2 * NIQ + NMP + 2;
  localparam int unsigned RI_M = 2 * NIQ, RI_S = 2 * NIQ + NMP, RI_F = 2 * NIQ + NMP + 1;
  logic [NRI-1:0][PRW-1:0] ira;
  logic [NRI-1:0][63:0] ird;
  // FP read ports: three for each pipe, store data
  localparam int unsigned NRF = 3 * NFP + 1;
  logic [NRF-1:0][PRW-1:0] fra;
  logic [NRF-1:0][63:0] frd;
  always_comb begin
    for (int k = 0; k < NIQ; k++) begin
      ira[2*k]   = r_t[k][0][PRW-1:0];
      ira[2*k+1] = r_t[k][1][PRW-1:0];
    end
    for (int p = 0; p < NMP; p++) ira[RI_M+p] = rm_t[p][PRW-1:0];
    ira[RI_S] = std_tag[PRW-1:0];
    ira[RI_F] = rf_t[0][0][PRW-1:0];
    for (int n = 0; n < NFP; n++) for (int k = 0; k < 3; k++) fra[3*n+k] = rf_t[n][k][PRW-1:0];
    fra[NRF-1] = std_tag[PRW-1:0];
  end
  lv_rf #(
      .N (NPI),
      .NR(NRI),
      .NW(NWI),
      .Z (1'b1)
  ) u_irf (
      .clk,
      .ra(ira),
      .rd(ird),
      .w (wbi)
  );
  lv_rf #(
      .N (NPF),
      .NR(NRF),
      .NW(NWF),
      .Z (1'b0)
  ) u_frf (
      .clk,
      .ra(fra),
      .rd(frd),
      .w (wbf)
  );

  // bypass sources: results computed in this cycle and write-back registers
  wbus_t   [NWI-1:0] xi;  // ALUs, loads (X_LD), long (X_LG)
  wbus_t   [NWF-1:0] xf;  // FP pipes, loads

  // branch records, indexed by checkpoint
  brinfo_t           bitab                                  [0:NSNAP-1];
  always_ff @(posedge clk)
    for (int s = 0; s < DW; s++)
      if (ds_v[s] && ds[s].d.snap)
        bitab[ds[s].snap] <= ds[s].d.bi;  // from the first cycle in DS on: the checkpoint is its own, and dp_go is late

  // ================================================================ EX stage
  logic [NIQ-1:0] e_v, x_ok;
  intp_t [NIQ-1:0]           e_p;
  rob_t  [NIQ-1:0]           e_r;
  logic  [NIQ-1:0][LDVW-1:0] e_l;
  logic [NIQ-1:0][63:0] e_a, e_b;
  aluc_t [NIQ-1:0] e_c, r_c;  // ALU controls
  brinfo_t [NBR-1:0] e_bi;
  // short names: queue 0 with the CSR and system operations, and the queue with the multiplier and divider
  intp_t e0_p, e1_p;
  rob_t e0_r, e1_r;
  logic [63:0] e0_a, e1_a, e1_b;
  logic x0_ok, x1_ok, e1_v;
  logic [LDVW-1:0] e1_l;
  assign {e0_p, e0_r, e0_a, x0_ok} = {e_p[0], e_r[0], e_a[0], x_ok[0]};
  assign {e1_p, e1_r, e1_a, e1_b, x1_ok, e1_v, e1_l} = {
    e_p[QMD], e_r[QMD], e_a[QMD], e_b[QMD], x_ok[QMD], e_v[QMD], e_l[QMD]
  };
  logic  [NMP-1:0]           ag_v;
  memp_t [NMP-1:0]           ag;
  rob_t  [NMP-1:0]           ag_r;
  logic  [NMP-1:0][LDVW-1:0] ag_l;
  logic  [NMP-1:0][    63:0] ag_base;
  function automatic logic [63:0] sx32(input logic [31:0] x);
    return {{32{x[31]}}, x};
  endfunction
  // operands
  logic [NIQ-1:0][63:0] b_a, b_b;
  logic [NMP-1:0][63:0] bm;
  for (genvar k = 0; k < NIQ; k++) begin : g_opr
    if (k < NBR) begin : g_pc  // operations with the pc
      logic link;
      assign link = (r_p[k].op == ALU_LINK) & (r_p[k].fu == FU_ALU);  // pc + 2 or 4
      always_comb begin
        r_c[k] = alu_dec(link ? ALU_ADD : r_p[k].op, r_p[k].w);
        if (r_p[k].fu == FU_BRU) begin
          r_c[k] = '0;
          r_c[k].r_x = 1'b1;
        end  // the link address of a JALR
      end
      lv_byp #(
          .NX(NWI),
          .NW(NWI)
      ) u_a (
          .p  (r_t[k][0][PRW-1:0]),
          .rfd(ird[2*k]),
          .ov (r_p[k].use_pc & (r_p[k].fu == FU_ALU)),
          .od ({{24{r_p[k].pc[VAW-1]}}, r_p[k].pc}),
          .x  (xi),
          .w  (wbi),
          .y  (b_a[k])
      );
      lv_byp #(
          .NX(NWI),
          .NW(NWI)
      ) u_b (
          .p  (r_t[k][1][PRW-1:0]),
          .rfd(ird[2*k+1]),
          .ov (link | r_p[k].use_imm),
          .od (link ? (r_p[k].rvc ? 64'd2 : 64'd4) : sx32(r_p[k].imm)),
          .x  (xi),
          .w  (wbi),
          .y  (b_b[k])
      );
    end else begin : g_npc
      assign r_c[k] = alu_dec(r_p[k].op, r_p[k].w);
      lv_byp #(
          .NX(NWI),
          .NW(NWI)
      ) u_a (
          .p  (r_t[k][0][PRW-1:0]),
          .rfd(ird[2*k]),
          .ov (1'b0),
          .od ('0),
          .x  (xi),
          .w  (wbi),
          .y  (b_a[k])
      );
      lv_byp #(
          .NX(NWI),
          .NW(NWI)
      ) u_b (
          .p  (r_t[k][1][PRW-1:0]),
          .rfd(ird[2*k+1]),
          .ov (r_p[k].use_imm),
          .od (sx32(r_p[k].imm)),
          .x  (xi),
          .w  (wbi),
          .y  (b_b[k])
      );
    end
  end
  for (genvar p = 0; p < NMP; p++) begin : g_opm
    lv_byp #(
        .NX(NWI),
        .NW(NWI)
    ) u_m (
        .p  (rm_t[p][PRW-1:0]),
        .rfd(ird[RI_M+p]),
        .ov (1'b0),
        .od ('0),
        .x  (xi),
        .w  (wbi),
        .y  (bm[p])
    );
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      e_v  <= '0;
      ag_v <= '0;
      e_l  <= '0;
      ag_l <= '0;
    end else begin
      for (int k = 0; k < NIQ; k++) begin
        e_v[k] <= live(r_v[k], kill, r_r[k], cnq[CN_X], r_l[k]);
        e_l[k] <= ldv_age(r_l[k]);
      end
      for (int p = 0; p < NMP; p++) begin
        ag_v[p] <= live(rm_v[p], kill, rm_r[p], cnq[CN_X], rm_l[p]);
        ag_l[p] <= ldv_age(rm_l[p]);
      end
    end
  always_ff @(posedge clk) begin
    e_p <= r_p;
    e_r <= r_r;
    e_c <= r_c;
    e_a <= b_a;
    e_b <= b_b;
    for (int n = 0; n < NBR; n++) e_bi[n] <= bitab[r_p[n].snap];
    ag <= rm_p;
    ag_r <= rm_r;
    ag_base <= bm;
  end

  // ---- ALUs and branch units
  logic [NBR-1:0] misp, btaken;
  vpc_t [NBR-1:0] btgt, blink, bbrpc;
  for (genvar k = 0; k < NIQ; k++) begin : g_alu
    logic [63:0] y, lnk;
    assign x_ok[k] = live(e_v[k], kill, e_r[k], cnq[CN_X], e_l[k]);
    if (k < NBR) begin : g_l
      assign lnk = {{24{blink[k][VAW-1]}}, blink[k]};
    end else begin : g_n
      assign lnk = '0;
    end
    lv_alu u_alu (
        .c(e_c[k]),
        .a(e_a[k]),
        .b(e_b[k]),
        .x(lnk),
        .y
    );
    assign xi[k].v = e_v[k] & e_p[k].rd_v & (e_p[k].fu == FU_ALU | (k < NBR & e_p[k].fu == FU_BRU));
    assign xi[k].p = e_p[k].pd;
    assign xi[k].data = y;
  end

  // branch result registers
  rob_t      [NBR-1:0] br_robn;
  redirect_t [NBR-1:0] br_rd;
  bpupd_t    [NBR-1:0] br_up;
  logic [NBR-1:0] br_tk, br_cd;  // taken, conditional
  for (genvar n = 0; n < NBR; n++) begin : g_br
    lv_bru u_bru (
        .op    (e_p[n].op),
        .a     (e_a[n]),
        .b     (e_b[n]),
        .imm   (e_p[n].imm),
        .pc    (e_p[n].pc),
        .rvc   (e_p[n].rvc),
        .bi    (e_bi[n]),
        .misp  (misp[n]),
        .taken (btaken[n]),
        .target(btgt[n]),
        .link  (blink[n]),
        .brpc  (bbrpc[n])
    );
    logic x_br;
    assign x_br = x_ok[n] & (e_p[n].fu == FU_BRU);
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        br_v[n] <= 1'b0;
        br_misp[n] <= 1'b0;
        br_cd[n] <= 1'b0;
      end else begin
        br_v[n] <= x_br;
        br_misp[n] <= x_br & misp[n];
        br_cd[n] <= x_br & ~e_p[n].op[3];
      end
    always_ff @(posedge clk) begin
      br_robn[n] <= e_r[n];
      br_snap[n] <= e_p[n].snap;
      br_rd[n] <= '0;
      br_rd[n].valid <= 1'b1;
      br_rd[n].pc <= btaken[n] ? btgt[n] : blink[n];
      br_rd[n].ghr_v <= 1'b1;
      br_rd[n].ghr <= btaken[n] ? hist_tk(e_bi[n].ghr, bbrpc[n], btgt[n]) : e_bi[n].ghr;
      br_rd[n].hb <= (btaken[n] | (&bbrpc[n][3:1])) ? hist_mark(
          e_bi[n].ghr, btaken[n]
      ) : e_bi[n].hb;
      br_rd[n].same <= ~btaken[n] & ~(&bbrpc[n][3:1]);  // go on in the same block
      br_rd[n].tfx <= tg_fidxs(hist_back(e_bi[n].ghr, e_bi[n].hb));
      br_rd[n].fx <= tg_fidxs(e_bi[n].ghr);
      br_rd[n].ras_v <= 1'b1;
      br_rd[n].ras_ptr   <= (e_bi[n].ty == BT_CALL) ? e_bi[n].ras_ptr + 1'b1 : (e_bi[n].ty == BT_RET) ? e_bi[n].ras_ptr - 1'b1 : e_bi[n].ras_ptr;
      br_rd[n].ras_top_v <= (e_bi[n].ty != BT_RET);
      br_rd[n].ras_top <= (e_bi[n].ty == BT_CALL) ? blink[n] : e_bi[n].ras_top;
      br_up[n] <= '0;
      br_tk[n] <= btaken[n];
      br_up[n].pc <= bbrpc[n];
      br_up[n].target <= btgt[n];
      br_up[n].ty <= e_bi[n].ty;
      br_up[n].way_v <= e_bi[n].btb_hit;
      br_up[n].way <= e_bi[n].btb_way;
    end
  end
  // Training of the direction tables.  In program order: when the checkpoint of a branch is given free, it and all older ones are
  // resolved, so it was not behind a mispredicted one.  Its record still lies in bitab, only the outcome is kept beside it.
  if (TRN_ORD) begin : g_tro
    typedef struct packed {
      logic cond, taken;
      vpc_t pc;
    } brres_t;
    brres_t res[0:NSNAP-1];
    brres_t r;
    assign r = res[ck_ix];
    always_ff @(posedge clk) begin
      for (int n = 0; n < NBR; n++)
      if (br_v[n]) res[br_snap[n]] <= '{cond: br_cd[n], taken: br_tk[n], pc: br_up[n].pc};
      bp_trn <= '0;
      bp_trn[0] <= mk_trn(bitab[ck_ix], r.taken, r.pc);
      bp_trn[0].valid <= rst_n & ck_rel & r.cond;
    end
`ifndef SYNTHESIS
    // record and outcome are those of the same branch
    vpc_t ck_pc[0:NSNAP-1];
    always_ff @(posedge clk) begin
      for (int s = 0; s < DW; s++)
      if (ds_v[s] && ds[s].d.snap)
        ck_pc[ds[s].snap] <= ds[s].d.rvc ? ds[s].d.pc : ds[s].d.pc + 40'd2;
      if (rst_n & ck_rel)
        a_trn :
        assert (ck_pc[ck_ix] == r.pc)
        else $error("training of the direction tables: record of another branch");
    end
`endif
  end else begin : g_trx
    for (genvar n = 0; n < NBR; n++) begin : g_n
      always_ff @(posedge clk) begin
        bp_trn[n] <= mk_trn(e_bi[n], btaken[n], bbrpc[n]);
        bp_trn[n].valid <= x_ok[n] & (e_p[n].fu == FU_BRU) & ~e_p[n].op[3];
      end
    end
  end
  // the oldest mispredicted branch of the cycle
  logic br_sel;
  rob_t br_rob;
  if (NBR == 1) begin : g_bs1
    assign br_sel = 1'b0;
  end else begin : g_bs2
    logic y;  // the branch of unit 1 is older
    always_ff @(posedge clk) y <= rob_younger(e_r[0], e_r[NBR-1]);
    assign br_sel = br_misp[NBR-1] & (~br_misp[0] | y);
  end
  assign br_rob  = br_robn[br_sel];
  assign bk_snap = br_snap[br_sel];
  always_comb begin
    be_rd = '0;
    if (rob_rd.valid) be_rd = rob_rd;
    else if (|br_misp) be_rd = br_rd[br_sel];
    bp_upd       = br_up[br_sel];
    bp_upd.valid = br_misp[br_sel] & br_tk[br_sel];
    if (!bp_upd.valid && rn_fire) bp_upd = rn_ups;
  end

  // ---- CSR instructions (oldest instruction only)
  logic csr_go, csr_ill, cq_v, cq_rdv;
  logic [63:0] csr_rd, cq_d;
  logic    [PRW-1:0] cq_p;
  rob_t              cq_r;
  excrep_t           ex_csr;
  logic              cq_take;
  logic    [   31:0] e0_csrinst;
  assign csr_go = x0_ok & (e0_p.fu == FU_CSR);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cq_v   <= 1'b0;
      ex_csr <= '0;
    end else begin
      if (csr_go & ~csr_ill) cq_v <= 1'b1;
      else if (cq_take | kill.all) cq_v <= 1'b0;
      ex_csr.v     <= csr_go & csr_ill;
      ex_csr.rob   <= e0_r;
      ex_csr.cause <= EXC_ILLEGAL;
      ex_csr.tval  <= {32'd0, e0_csrinst};
    end
  always_ff @(posedge clk)
    if (csr_go) begin
      cq_d   <= csr_rd;
      cq_p   <= e0_p.pd;
      cq_rdv <= e0_p.rd_v;
      cq_r   <= e0_r;
    end
  // the faulting instruction word is rebuilt for mtval
  logic [4:0] e0_csrrd;
  assign e0_csrinst = {e0_p.imm[11:0], e0_p.imm[16:12], e0_p.op[2:0], e0_csrrd, 7'h73};
  // architectural rd is kept by the ROB; the CSR at the head is entry 'head'
  logic [4:0] rob_head_rd;
  assign e0_csrrd = rob_head_rd;

  // ---- system operations (oldest instruction only)
  typedef enum logic [2:0] {
    SY_IDLE,
    SY_WFI,
    SY_DRAIN,
    SY_CLEAN,
    SY_ACT,
    SY_DONE
  } sy_e;
  sy_e        sst;
  logic [5:0] sop;
  rob_t       srob;
  logic drained, clean_req, clean_done;
  assign wfi_idle  = (sst == SY_WFI);
  assign clean_req = (sst == SY_CLEAN);
  // Translations also depend on the protection of the page tables, so writing the PMP registers has the effect of a fence.
  assign tlb_flush = ((sst == SY_ACT) & (sop == SYS_SFENCE)) | pmp_upd;
  assign fencei    = (sst == SY_ACT) & (sop == SYS_FENCEI);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      sst  <= SY_IDLE;
      sop  <= '0;
      srob <= '0;
    end else
      case (sst)
        SY_IDLE:
        if (x0_ok && e0_p.fu == FU_SYS) begin
          sop  <= e0_p.op;
          srob <= e0_r;
          sst  <= (e0_p.op == SYS_WFI) ? SY_WFI : SY_DRAIN;
        end
        SY_WFI:   if (wfi_wake) sst <= SY_DONE;
        SY_DRAIN: if (drained) sst <= (sop == SYS_FENCEI) ? SY_CLEAN : SY_ACT;
        SY_CLEAN: if (clean_done) sst <= SY_ACT;
        SY_ACT:   sst <= SY_DONE;
        default:  sst <= SY_IDLE;
      endcase

  // ---- multiply and bit count, divide
  logic m2_v, m3_v, m2_rdv, m3_rdv, e1_mul;
  logic [PRW-1:0] m2_p, m3_p;
  rob_t m2_r, m3_r;
  logic [63:0] mul_y;
  assign e1_mul = e1_v & (e1_p.fu == FU_MUL);
  lv_mul u_mul (
      .clk,
      .op(e1_p.op),
      .w (e1_p.w),
      .a (e1_a),
      .b (e1_b),
      .y (mul_y)
  );
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      m2_v <= 1'b0;
      m3_v <= 1'b0;
    end else begin
      m2_v <= x1_ok & (e1_p.fu == FU_MUL);
      m3_v <= m2_v & ~is_killed(kill, m2_r);
    end
  always_ff @(posedge clk) begin
    m2_p   <= e1_p.pd;
    m2_r   <= e1_r;
    m2_rdv <= e1_p.rd_v;
    m3_p   <= m2_p;
    m3_r   <= m2_r;
    m3_rdv <= m2_rdv;
  end

  logic dv_busy, dv_done, dv_take, dv_rdv, dv_kill;
  logic [   63:0] dv_y;
  logic [PRW-1:0] dv_p;
  rob_t           dv_r;
  assign dv_kill = dv_busy & is_killed(kill, dv_r);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) div_block <= 1'b0;
    else
      div_block <= dv_busy | (s_v[QMD] & (s_p[QMD].fu == FU_DIV)) | (r_v[QMD] & (r_p[QMD].fu == FU_DIV)) | (e1_v & (e1_p.fu == FU_DIV));
  lv_div u_div (
      .clk,
      .rst_n,
      .start(x1_ok & (e1_p.fu == FU_DIV)),
      .op   (e1_p.op[2:0]),
      .w    (e1_p.w),
      .a    (e1_a),
      .b    (e1_b),
      .kill (dv_kill),
      .busy (dv_busy),
      .done (dv_done),
      .take (dv_take),
      .y    (dv_y)
  );
  always_ff @(posedge clk)
    if (x1_ok && e1_p.fu == FU_DIV) begin
      dv_p   <= e1_p.pd;
      dv_r   <= e1_r;
      dv_rdv <= e1_p.rd_v;
    end

  // ================================================================ FP pipes
  // Pipe 0 has the operations with integer registers and the divider, so the integer operand, the divider state and the FIFO of
  // integer results exist once.  Everything else is there for each pipe.
  typedef struct packed {
    logic            v;
    rob_t            rob;
    logic [PRW-1:0]  p;
    logic            isint, isdiv;
    logic [LDVW-1:0] ldv;
  } fsr_t;
  fsr_t [NFP-1:0][FP_LAT_MAX+2:0] fsr, fsr_n;
  logic [NFP-1:0]           fx_v;
  fpp_t [NFP-1:0]           fx_p;
  rob_t [NFP-1:0]           fx_r;
  logic [NFP-1:0][LDVW-1:0] fx_l;
  logic [63:0] fx_i, bf_i;
  logic [NFP-1:0][63:0] fres;
  logic [NFP-1:0][ 4:0] ffl;
  logic [63:0] f0_int;  // integer result of pipe 0
  logic [ 4:0] fd_fl;
  logic        fd_dn;
  logic fx0_ok, fx_isdiv, rf_isdiv;
  logic fd_act, fd_sch, fd_ins, fd_take, fd_kill;
  rob_t           fd_r;
  logic [PRW-1:0] fd_p;
  logic           fcred;
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_bfi (
      .p  (rf_t[0][0][PRW-1:0]),
      .rfd(ird[RI_F]),
      .ov (1'b0),
      .od ('0),
      .x  (xi),
      .w  (wbi),
      .y  (bf_i)
  );
  for (genvar n = 0; n < NFP; n++) begin : g_fp
    logic [2:0][63:0] bf, fx;  // operands
    for (genvar k = 0; k < 3; k++) begin : g_opr
      lv_byp #(
          .NX(NWF),
          .NW(NWF)
      ) u_b (
          .p  (rf_t[n][k][PRW-1:0]),
          .rfd(frd[3*n+k]),
          .ov (1'b0),
          .od ('0),
          .x  (xf),
          .w  (wbf),
          .y  (bf[k])
      );
    end
    always_ff @(posedge clk) fx <= bf;
    lv_fpu_if fpif ();
    lv_fpu #(
        .ALL(n == 0)
    ) u_fpu (
        .clk,
        .rst_n,
        .fp(fpif)
    );
    assign fpif.op  = fx_p[n].op;
    assign fpif.fmt = fx_p[n].fmt;
    assign fpif.rm  = fx_p[n].rm;
    assign fpif.a   = fx[0];
    assign fpif.b   = fx[1];
    assign fpif.c   = fx[2];
    assign fres[n]  = fpif.rsp_data;
    if (n == 0) begin : g_all
      assign fpif.req      = fx_isdiv ? fx0_ok : fx_v[0];
      assign fpif.ia       = fx_i;
      assign fpif.div_kill = fd_kill;
      assign fpif.div_take = fd_take;
      assign fpif.div_sel  = fsr[0][0].isdiv;
      assign ffl[0]        = fsr[0][0].isdiv ? fd_fl : fpif.rsp_flags;
      assign f0_int        = fpif.rsp_int;
      assign fd_dn         = fpif.div_done;
      assign fd_fl         = fpif.div_flags;
    end else begin : g_any
      assign fpif.req      = fx_v[n];
      assign fpif.ia       = '0;
      assign fpif.div_kill = 1'b0;
      assign fpif.div_take = 1'b0;
      assign fpif.div_sel  = 1'b0;
      assign ffl[n]        = fpif.rsp_flags;
    end
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      fx_v <= '0;
      fx_l <= '0;
    end else
      for (int n = 0; n < NFP; n++) begin
        fx_v[n] <= live(rf_v[n], kill, rf_r[n], cnq[CN_FX+n], rf_l[n]);
        fx_l[n] <= ldv_age(rf_l[n]);
      end
  always_ff @(posedge clk) begin
    fx_p <= rf_p;
    fx_r <= rf_r;
    fx_i <= bf_i;
  end
  always_ff @(posedge clk) begin
    rf_isdiv <= (fp_class(sf_p[0].op) == FPC_DIV);
    fx_isdiv <= rf_isdiv;
  end
  assign fx0_ok  = live(fx_v[0], kill, fx_r[0], cnq[CN_FX], fx_l[0]);
  assign fd_kill = fd_act & is_killed(kill, fd_r);
  assign fd_take = fsr[0][0].v & fsr[0][0].isdiv;

  // result bus reservation: slot k holds the operation whose result appears
  // k cycles from now
  logic fd_done;  // the divider holds its result until it is taken
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) fd_done <= 1'b0;
    else fd_done <= fd_act & fd_dn;
  assign fd_ins = fd_act & fd_done & ~fd_sch & ~fsr[0][3].v & ~is_killed(kill, fd_r);
  logic ncred;  // credit for the next cycle; pops count one cycle later
  logic [2:0] f2i_cnt;
  always_comb begin
    logic [2:0] nint;
    fsr_n = '0;
    for (int n = 0; n < NFP; n++) begin
      for (int k = 0; k < FP_LAT_MAX + 2; k++) begin
        fsr_n[n][k]     = fsr[n][k+1];
        fsr_n[n][k].v   = live(fsr[n][k+1].v, kill, fsr[n][k+1].rob, cnq[CN_FX+n], fsr[n][k+1].ldv);
        fsr_n[n][k].ldv = ldv_age(fsr[n][k+1].ldv);
      end
      for (int k = 2; k <= FP_LAT_MAX; k++)
      if (sf_p[n].lat[k])  // fp_block keeps this slot free
        fsr_n[n][k] = '{
            v: sf_v[n],
            rob: sf_r[n],
            p: sf_p[n].pd,
            isint: (n == 0) & ~sf_p[n].rd_fp,
            isdiv: 1'b0,
            ldv: ldv_age(sf_l[n])
        };
    end
    if (fd_ins) fsr_n[0][2] = '{v: 1'b1, rob: fd_r, p: fd_p, isint: 1'b0, isdiv: 1'b1, ldv: '0};
    // integer results go through a small FIFO: limit the number in flight
    nint = f2i_cnt;
    for (int k = 0; k <= FP_LAT_MAX + 2; k++) nint = nint + 3'(fsr[0][k].v & fsr[0][k].isint);
    ncred = (sf_v[0] & ~sf_p[0].rd_fp) ? (nint < 3'd3) : (nint < 3'd4);
    for (int c = 0; c < 8; c++) begin
      logic [3:0] l;
      l = fp_latency(2'(c >> 1), 1'(c));
      if (fpcls_e'(2'(c >> 1)) == FPC_DIV)
        fp_block[0][c] = fd_act | (rf_v[0] & rf_isdiv) | (fx_v[0] & fx_isdiv);
      else
        fp_block[0][c] = fsr[0][l + 4'd1].v | (fd_act & fd_done & ~fd_sch & (l == 4'd2)) | (~fcred & (fpcls_e'(2'(c >> 1)) != FPC_FMA));
      for (int n = 1; n < NFP; n++) fp_block[n][c] = fsr[n][l + 4'd1].v;
    end
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      fsr <= '0;
      fd_act <= 1'b0;
      fd_sch <= 1'b0;
      fcred <= 1'b1;
    end else begin
      fsr   <= fsr_n;
      fcred <= ncred;
      if (fx0_ok & fx_isdiv) begin
        fd_act <= 1'b1;
        fd_sch <= 1'b0;
      end else if (fd_take | fd_kill) fd_act <= 1'b0;
      else if (fd_ins) fd_sch <= 1'b1;
    end
  always_ff @(posedge clk)
    if (fx0_ok & fx_isdiv) begin
      fd_r <= fx_r[0];
      fd_p <= fx_p[0].pd;
    end
  logic [NFP-1:0] f0_ok;
  // wakeups ignore kills everywhere: all consumers are younger and die as well
  for (genvar n = 0; n < NFP; n++) begin : g_wkf
    assign wk[X_FP+n] = '{
            v: fsr[n][2].v & ~ldv_hit(fsr[n][2].ldv, cnq[CN_FX+n]) & ~fsr[n][2].isint,
            tag: {1'b1, fsr[n][2].p},
            ldv: ldv_age(fsr[n][2].ldv)
        };
    assign f0_ok[n] = fsr[n][0].v & ~is_killed(kill, fsr[n][0].rob);
    assign xf[n] = '{v: fsr[n][0].v & ~fsr[n][0].isint, p: fsr[n][0].p, data: fres[n]};
  end
  logic [NFP-1:0] wbf_cp, wbf_ff;
  rob_t [NFP-1:0] wbf_r;
  logic [NFP-1:0][4:0] wbf_fl;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wbf_cp <= '0;
      wbf_ff <= '0;
    end else
      for (int n = 0; n < NFP; n++) begin
        wbf_cp[n] <= f0_ok[n] & ~fsr[n][0].isint;
        wbf_ff[n] <= f0_ok[n];
      end
  always_ff @(posedge clk) begin
    for (int n = 0; n < NFP; n++) wbf_r[n] <= fsr[n][0].rob;
    wbf_fl <= ffl;
  end

  // FP -> integer results
  typedef struct packed {
    logic v;
    logic rdv;
    rob_t rob;
    logic [PRW-1:0] p;
    logic [63:0] d;
  } f2i_t;
  f2i_t [3:0] f2i;
  logic f2i_pop, f2i_take, f2i_push;
  // The oldest result is always in f2i[0], so that the bypass network does not wait for a selection.
  assign f2i_push = fsr[0][0].v & fsr[0][0].isint;
  assign f2i_pop  = (f2i_cnt != 0) & (~f2i[0].v | f2i_take);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      f2i <= '0;
      f2i_cnt <= '0;
    end else begin
      f2i_t [4:0] y;
      y = {f2i_t'('0), f2i};
      for (int i = 0; i < 4; i++) y[i].v = f2i[i].v & ~is_killed(kill, f2i[i].rob);
      for (int i = 0; i < 4; i++) begin
        if (f2i_pop) f2i[i] <= y[i+1];
        else f2i[i] <= y[i];
        if (f2i_push && f2i_cnt == 3'(i) + 3'(f2i_pop))
          f2i[i] <= '{
              v: f0_ok[0],
              rdv: (fsr[0][0].p != '0),
              rob: fsr[0][0].rob,
              p: fsr[0][0].p,
              d: f0_int
          };
      end
      f2i_cnt <= f2i_cnt + 3'(f2i_push) - 3'(f2i_pop);
    end

  // ================================================= long-latency result port
  logic lg_ok;
  assign lg_ok    = ~m3_v & ~e1_mul;
  // a result killed in this cycle still takes the port, but is not written
  assign f2i_take = lg_ok & (f2i_cnt != 0) & f2i[0].v;
  assign cq_take  = lg_ok & ~f2i_take & cq_v;
  assign dv_take  = lg_ok & ~f2i_take & ~cq_v & dv_done;
  rob_t lg_r, wbl_r;
  logic lg_v, wbl_cp;
  wbus_t lg_x;
  wake_t lg_w;
  assign xi[X_LG] = lg_x;
  assign wk[X_LG] = lg_w;
  always_comb begin
    lg_x = '0;
    lg_v = 1'b0;
    lg_r = m3_r;
    if (m3_v) begin
      lg_v = 1'b1;
      lg_x = '{v: m3_rdv, p: m3_p, data: mul_y};
    end else if (f2i_take) begin
      lg_v = 1'b1;
      lg_x = '{v: f2i[0].rdv, p: f2i[0].p, data: f2i[0].d};
      lg_r = f2i[0].rob;
    end else if (cq_take) begin
      lg_v = 1'b1;
      lg_x = '{v: cq_rdv, p: cq_p, data: cq_d};
      lg_r = cq_r;
    end else if (dv_take) begin
      lg_v = 1'b1;
      lg_x = '{v: dv_rdv, p: dv_p, data: dv_y};
      lg_r = dv_r;
    end
    if (is_killed(kill, lg_r)) lg_v = 1'b0;
    if (e1_mul)
      lg_w = '{v: ~ldv_hit(e1_l, cnq[CN_X]) & e1_p.rd_v, tag: {1'b0, e1_p.pd}, ldv: '0};
    else lg_w = '{v: ~m3_v & lg_x.v, tag: {1'b0, lg_x.p}, ldv: '0};
  end

  // ============================================================= write-back
  logic  [NWI-1:0] wbi_v;
  logic  [NWF-1:0] wbf_v;
  wbus_t [NWI-1:0] wbi_d;
  wbus_t [NWF-1:0] wbf_d;
  always_comb begin
    wbi = wbi_d;
    wbf = wbf_d;
    for (int k = 0; k < NWI; k++) wbi[k].v = wbi_v[k];
    for (int k = 0; k < NWF; k++) wbf[k].v = wbf_v[k];
  end
  logic [NIQ-1:0] x_cp;
  rob_t [NIQ-1:0] x_r;
  logic [NLP-1:0] r3_v, r3_ok, r3_fp;
  logic [NLP-1:0][PRW-1:0] r3_p;
  logic [NLP-1:0][63:0] r3_data;
  for (genvar p = 0; p < NLP; p++) begin : g_xl
    assign xi[X_LD+p] = '{v: r3_v[p] & ~r3_fp[p], p: r3_p[p], data: r3_data[p]};
    assign xf[NFP+p]  = '{v: r3_v[p] &  r3_fp[p], p: r3_p[p], data: r3_data[p]};
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wbi_v  <= '0;
      wbf_v  <= '0;
      x_cp   <= '0;
      wbl_cp <= 1'b0;
    end else begin
      for (int k = 0; k < NIQ; k++) begin
        wbi_v[k] <= xi[k].v & x_ok[k];
        x_cp[k]  <= x_ok[k] & (e_p[k].fu == FU_ALU | (k < NBR & e_p[k].fu == FU_BRU));
      end
      for (int p = 0; p < NLP; p++) begin
        wbi_v[X_LD+p] <= xi[X_LD+p].v & r3_ok[p];
        wbf_v[NFP+p] <= xf[NFP+p].v & r3_ok[p];
      end
      wbi_v[X_LG] <= xi[X_LG].v & lg_v;
      for (int n = 0; n < NFP; n++) wbf_v[n] <= f0_ok[n] & ~fsr[n][0].isint;
      wbl_cp      <= lg_v;
    end
  always_ff @(posedge clk) begin
    wbi_d <= xi;
    wbf_d <= xf;
    x_r   <= e_r;
    wbl_r <= lg_r;
  end

  // ====================================================================== LSU
  logic dm_req, dm_st, dm_ack, dm_done, dm_fill, pt_req, pt_rsp, pt_err;
  logic [26:0] dm_vpn;
  logic [PAW-1:0] pt_pa;
  logic [63:0] pt_data;
  wake_t [NLP-1:0] lwk;
  logic [NLP-1:0] cp_ld_v;
  rob_t [NLP-1:0] cp_ld_r;
  logic cp_st_v, rp_v;
  rob_t cp_st_r, rp_r;
  excrep_t ex_ls;
  logic d_arv, d_arr, d_rv, d_awv, d_awr, d_wv, d_wr, d_wl, d_bv, ev_dc, ev_walk;
  logic [EVW-1:0] d_awid, d_bid;
  logic [PAW-1:0] d_ara, d_awa;
  logic [MSW-1:0] d_arid, d_rid;
  logic [127:0] d_wd;
  logic uc_req, uc_we, uc_ack, uc_rsp, uc_err;
  logic [PAW-1:0] uc_addr;
  logic [1:0] uc_size;
  logic [63:0] uc_wdata, uc_rdata;
  logic [7:0] uc_wstrb;
  fu_e [DW-1:0] lfu;
  logic [DW-1:0][5:0] lop;
  logic [DW-1:0] lw, lrdv, lrdfp, ldwr;
  logic [DW-1:0] ldan;
  logic [DW-1:0][LDVW-1:0] ldal;
  logic [DW-1:0][PRW-1:0] lpd;
  logic [DW-1:0][8:0] lhash;
  ptag_t [NWR-1:0] wrt;
  logic [NWR-1:0] wrv;
  always_comb begin
    for (int s = 0; s < DW; s++) begin
      lfu[s] = ds[s].d.fu;
      lop[s] = ds[s].d.op;
      lw[s] = ds[s].d.w;
      lrdv[s] = ds[s].d.rd_v;
      lrdfp[s] = ds[s].d.rd_fp;
      lpd[s] = ds[s].pd;
      lhash[s] = ds[s].d.pc[9:1] ^ {5'd0, ds[s].d.pc[13:10]};
      ldwr[s] = td[s][PRW] ? fwr[td[s][FPW-1:0]] : iwr[td[s][IPW-1:0]];
      for (int k = 0; k < NWI; k++) if (wbi[k].v && td[s] == {1'b0, wbi[k].p}) ldwr[s] = 1'b1;
      for (int k = 0; k < NWF; k++) if (wbf[k].v && td[s] == {1'b1, wbf[k].p}) ldwr[s] = 1'b1;
      if (td[s] == '0) ldwr[s] = 1'b1;
      {ldan[s], ldal[s]} = tag_state(
        td[s],
        td[s][PRW] ? frdy[td[s][FPW-1:0]] : irdy[td[s][IPW-1:0]],
        td[s][PRW] ? fldv[td[s][FPW-1:0]] : ildv[td[s][IPW-1:0]],
        '0,
        wkq,
        cnq[CN_D],
        '0
      );
    end
    for (int k = 0; k < NWI; k++) begin
      wrt[k] = {1'b0, wbi[k].p};
      wrv[k] = wbi[k].v;
    end
    for (int k = 0; k < NWF; k++) begin
      wrt[NWI+k] = {1'b1, wbf[k].p};
      wrv[NWI+k] = wbf[k].v;
    end
  end
  for (genvar p = 0; p < NLP; p++) begin : g_wkl
    assign wk[X_LD+p] = lwk[p];
  end

  lv_lsu u_lsu (
      .clk,
      .rst_n,
      .dram_end,
      .kill,
      .dvm,
      .pmp,
      .lq_rdy    (lrdy),
      .sq_rdy    (srdy),
      .dp_lq,
      .dp_sq,
      .dp_dep,
      .dp_dlo,
      .dp_dhi,
      .dp_lqv    (dp_go & isld),
      .dp_sqv    (dp_go & isst),
      .dp_ld     (ds_v & isld),
      .dp_st     (ds_v & isst),
      .dp_stay   (ds_v & ~dp_go),
      .dp_rob,
      .dp_fu     (lfu),
      .dp_op     (lop),
      .dp_w      (lw),
      .dp_rdv    (lrdv),
      .dp_rdfp   (lrdfp),
      .dp_pd     (lpd),
      .dp_dtag   (td),
      .dp_dwr    (ldwr),
      .dp_dan    (ldan),
      .dp_dal    (ldal),
      .dp_hash   (lhash),
      .iq_stall,
      .iq_ldblock,
      .iq_ld     (sm_ld),
      .ag_v,
      .ag,
      .ag_rob    (ag_r),
      .ag_base,
      .ag_ldv    (ag_l),
      .rr_sta    (rm_v[SP] & (rm_p[SP].fu != FU_LD)),
      .rr_sq     (rm_p[SP].sq[SQ_W-1:0]),
      .std_tag,
      .std_data  (std_tag[PRW] ? frd[NRF-1] : ird[RI_S]),
      .wr_tag    (wrt),
      .wr_v      (wrv),
      .wkq,
      .wk        (lwk),
      .cancel,
      .cancel_n,
      .r3_v,
      .r3_ok,
      .r3_fp,
      .r3_p,
      .r3_data,
      .cp_ld_v,
      .cp_ld_rob (cp_ld_r),
      .cp_st_v,
      .cp_st_rob (cp_st_r),
      .ex        (ex_ls),
      .rp_v,
      .rp_rob    (rp_r),
      .rob_head,
      .rob_head_v,
      .c_ld,
      .c_st,
      .drain_req (sst == SY_DRAIN),
      .drained,
      .fen_wait,
      .clean_req,
      .clean_done,
      .tlb_flush,
      .mm_req    (dm_req),
      .mm_vpn    (dm_vpn),
      .mm_st     (dm_st),
      .mm_ack    (dm_ack),
      .mm_done   (dm_done),
      .mm_flt,
      .mm_cause,
      .mm_fill   (dm_fill),
      .mm_ent,
      .pt_req,
      .pt_pa,
      .pt_rsp,
      .pt_data,
      .pt_err,
      .ar_valid  (d_arv),
      .ar_ready  (d_arr),
      .ar_addr   (d_ara),
      .ar_id     (d_arid),
      .r_valid   (d_rv),
      .r_id      (d_rid),
      .r_data,
      .r_err,
      .r_last,
      .aw_valid  (d_awv),
      .aw_ready  (d_awr),
      .aw_addr   (d_awa),
      .aw_id     (d_awid),
      .w_valid   (d_wv),
      .w_ready   (d_wr),
      .w_data    (d_wd),
      .w_last    (d_wl),
      .b_valid   (d_bv),
      .b_id      (d_bid),
      .uc_req,
      .uc_we,
      .uc_addr,
      .uc_size,
      .uc_wdata,
      .uc_wstrb,
      .uc_ack,
      .uc_rsp,
      .uc_rdata,
      .uc_err,
      .ev_dcmiss (ev_dc),
      .ev_st,
      .ev_ls,
      .ev_dc     (ev_dcu),
      .tr_st_v   (trace_st_v),
      .tr_st_pa  (trace_st_pa),
      .tr_st_mask(trace_st_mask),
      .tr_st_data(trace_st_data),
      .dc_tag_req(sram_dc_tag_req),
      .dc_tag_rd (sram_dc_tag_rd),
      .dc_dat_req(sram_dc_dat_req),
      .dc_dat_rd (sram_dc_dat_rd)
  );

  lv_mmu u_mmu (
      .clk,
      .rst_n,
      .dram_end,
      .flush   (tlb_flush),
      .ivm,
      .dvm,
      .pbmte,
      .i_req   (im_req),
      .i_vpn   (im_vpn),
      .i_ack   (im_ack),
      .i_done  (im_done),
      .d_req   (dm_req),
      .d_vpn   (dm_vpn),
      .d_st    (dm_st),
      .d_ack   (dm_ack),
      .d_done  (dm_done),
      .flt     (mm_flt),
      .cause   (mm_cause),
      .i_fill  (im_fill),
      .d_fill  (dm_fill),
      .ent     (mm_ent),
      .pt_req,
      .pt_pa,
      .pt_rsp,
      .pt_data,
      .pt_err,
      .ev_walk,
      .ev_mm,
      .stlb_req(sram_stlb_req),
      .stlb_rd (sram_stlb_rd)
  );

  lv_biu u_biu (
      .clk,
      .rst_n,
      .i_arv,
      .i_arr,
      .i_ara,
      .i_arid,
      .i_rv,
      .i_rid,
      .d_arv,
      .d_arr,
      .d_ara,
      .d_arid,
      .d_rv,
      .d_rid,
      .d_awv,
      .d_awr,
      .d_awa,
      .d_awid,
      .d_wv,
      .d_wr,
      .d_wd,
      .d_wl,
      .d_bv,
      .d_bid,
      .r_data,
      .r_err,
      .r_last,
      .uc_req,
      .uc_we,
      .uc_addr,
      .uc_size,
      .uc_wdata,
      .uc_wstrb,
      .uc_ack,
      .uc_rsp,
      .uc_rdata,
      .uc_err,
      .ev_bus,
      .m_arvalid,
      .m_arready,
      .m_araddr,
      .m_arid,
      .m_arlen,
      .m_arsize,
      .m_arburst,
      .m_rvalid,
      .m_rready,
      .m_rdata,
      .m_rid,
      .m_rresp,
      .m_rlast,
      .m_awvalid,
      .m_awready,
      .m_awaddr,
      .m_awid,
      .m_awlen,
      .m_awsize,
      .m_awburst,
      .m_wvalid,
      .m_wready,
      .m_wdata,
      .m_wstrb,
      .m_wlast,
      .m_bvalid,
      .m_bready,
      .m_bid,
      .m_bresp
  );

  // ============================================================ ROB and CSRs
  logic
      ev_v,
      ev_trap,
      ev_int,
      ev_xret,
      ev_xret_m,
      ev_take,
      c_ffv,
      c_fpdirty,
      tr_v,
      tr_int,
      pe_replay,
      ev_brk,
      ev_stp,
      ev_park;
  logic [4:0] ev_cause, c_fflags, tr_cause;
  logic [63:0] ev_tval;
  vpc_t ev_pc, ev_tgt;
  lv_rob #(
      .NCP(NIQ + NLP + 3 + NFP),
      .NFF(NFP)
  ) u_rob (
      .clk,
      .rst_n,
      .boot_pc,
      .rdy     (rrdy),
      .dp_rob,
      .dp_v    (dp_go),
      .dp_p    (ds_v),
      .dp      (ds),
      .dp_done (done0),
      .cp_v    ({cp_ld_v, sst == SY_DONE, cp_st_v, wbf_cp, wbl_cp, x_cp}),
      .cp_rob  ({cp_ld_r, srob, cp_st_r, wbf_r, wbl_r, x_r}),
      .ff_v    (wbf_ff),
      .ff_rob  (wbf_r),
      .ff_flags(wbf_fl),
      .rp_v,
      .rp_rob  (rp_r),
      .ex_ls,
      .ex_csr,
      .br_kill (|br_misp),
      .br_killn(br_misp),
      .br_robn,
      .br_rob,
      .kill,
      .head    (rob_head),
      .head_v  (rob_head_v),
      .head_rd (rob_head_rd),
      .c_v,
      .c_rdv,
      .c_fp,
      .c_rd,
      .c_pd,
      .c_pold,
      .c_ld,
      .c_st,
      .c_ffv,
      .c_fflags,
      .c_fpdirty,
      .ev_v,
      .ev_trap,
      .ev_int,
      .ev_xret,
      .ev_xret_m,
      .ev_cause,
      .ev_tval,
      .ev_pc,
      .ev_tgt,
      .ev_take,
      .rd      (rob_rd),
      .cstk,
      .ev_brk,
      .ev_stp,
      .ev_park,
      .step    (dbg_step),
      .stp     (rob_stp),
      .dbg_rv,
      .dbg_rpc,
      .pe_replay,
      .ev_rob,
      .trace
  );

  lv_csr u_csr (
      .clk,
      .rst_n,
      .mtime,
      .irq_msip,
      .irq_mtip,
      .irq_meip,
      .irq_seip,
      .ex_v   (csr_go),
      .ex_f3  (e0_p.op[2:0]),
      .ex_addr(e0_p.imm[11:0]),
      .ex_nowr(e0_p.op[1] & (e0_p.imm[16:12] == 5'd0)),
      .ex_wd  (e0_p.op[2] ? {59'd0, e0_p.imm[16:12]} : e0_a),
      .ex_rd  (csr_rd),
      .ex_ill (csr_ill),
      .c_v,
      .c_fflags,
      .c_fpdirty,
      .ev_trap,
      .ev_int,
      .hpm_ev,
      .ev_xret,
      .ev_xret_m,
      .ev_cause,
      .ev_tval,
      .ev_pc,
      .ev_take,
      .ev_tgt,
      .tr_v,
      .tr_int,
      .tr_cause,
      .ev_brk,
      .ev_stp,
      .ev_park,
      .dbg_req,
      .dbg_rsp,
      .dbg,
      .step   (dbg_step),
      .dbg_rv,
      .dbg_rpc,
      .prv,
      .ivm,
      .dvm,
      .fs_off,
      .frm,
      .cbe,
      .tvm,
      .tw,
      .tsr,
      .pbmte,
      .pmp,
      .pmp_upd,
      .int_pend,
      .wfi_wake
  );

  // ================================================= performance monitoring: events
  // The slots of dispatch.  Every cycle outside of WFI has DW of them, and those in which no instruction goes have one reason: the
  // pipeline starts again (killing, and until the first instruction of the right path is in RN), or something behind is full, or
  // the front end has not delivered.  x_*: from the last cycle; late signals only go into these registers.
  logic [DW-1:0] x_v, x_go;
  logic
      x_kill,
      x_wfi,
      x_rd,
      x_rne,
      x_rns,
      x_nr,
      x_ns,
      x_rest,
      x_rec,
      x_bad,
      x_be,
      x_ld,
      x_sb,
      x_stall,
      x_csr;
  logic x_rob, x_lq, x_sq, x_iqi, x_iqm, x_iqf;
  assign x_stall = |(x_v & ~x_go);
  assign x_rns   = x_nr | x_ns | x_rest;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      {x_v, x_go} <= '0;
      {x_kill, x_wfi, x_rd, x_rne, x_nr, x_ns, x_rest, x_rec, x_bad, x_be, x_ld, x_sb, x_csr} <= '0;
      {x_rob, x_lq, x_sq, x_iqi, x_iqm, x_iqf} <= '0;
    end else begin
      x_v <= ds_v;
      x_go <= cgo;
      x_kill <= killing;
      x_wfi <= wfi_idle;
      x_rd <= be_rd.valid;
      x_rne <= ~(|rn_v);
      x_nr <= (|rn_vr) & ~rn_nv;
      x_ns <= |(rn_vr & ~rn_blk & ~rn_fit);
      x_rest <= (|rn_v) & ~rn_v[0];  // the rest of a group, which starts with slot 0: the slots before it are not the fault of the front end
      x_rec <= x_kill | x_rd | (x_rec & x_rne);
      // these two belong to the group that has come to DS meanwhile
      x_bad <= x_kill | (x_rec & x_rne);
      x_be <= x_stall | x_rns;
      x_ld <= ev_rob.head_ld;
      x_sb <= ev_ls.sb_full;
      x_csr <= csr_go;
      x_rob <= ~fits(ds_v, rrdy);
      x_lq <= ~fits(ds_v & isld, lrdy);
      x_sq <= ~fits(ds_v & isst, srdy);
      x_iqi <= 1'b0;
      for (int k = 0; k < NIQ; k++) if (!fits(qs[k], ifree[k])) x_iqi <= 1'b1;
      x_iqm <= ~fits(qs[NIQ], mfree);
      x_iqf <= 1'b0;
      for (int n = 0; n < NFP; n++) if (!fits(qs[NIQ+1+n], ffree[n])) x_iqf <= 1'b1;
    end
  logic [EVT_W-1:0] n_go, n_lost, n_st;
  logic l_rec, l_be;
  assign n_go   = EVT_W'($countones(x_go & {DW{~x_kill}}));
  assign n_lost = EVT_W'(DW) - n_go;
  assign l_rec  = x_kill | (~x_stall & x_bad);
  assign l_be   = ~l_rec & (x_stall | x_be);
  assign n_st   = EVT_W'($countones({r_v, rm_v, rf_v}));
  logic mp_cnd, mp_ret;  // the mispredicted branch
  assign mp_cnd = br_cd[br_sel];
  assign mp_ret = br_up[br_sel].ty == BT_RET;
  always_comb begin
    hpm_ev = '0;
    // several in a cycle
    hpm_ev.many[EV_CYCLES] = EVT_W'(1);
    hpm_ev.many[EV_INSTRET] = EVT_W'($countones(c_v));
    hpm_ev.many[EV_BR_EXEC] = EVT_W'($countones(br_v));
    hpm_ev.many[EV_BR_MISP] = EVT_W'(|br_misp);
    hpm_ev.many[EV_IC_MISS] = EVT_W'(ev_ic);
    hpm_ev.many[EV_DC_MISS] = EVT_W'(ev_dc);
    hpm_ev.many[EV_WALK] = EVT_W'(ev_walk);
    hpm_ev.many[EV_LOAD] = EVT_W'($countones(c_ld));
    hpm_ev.many[EV_STORE] = EVT_W'(ev_st);
    hpm_ev.many[EV_FE_EMPTY] = EVT_W'(d_v == '0);
    hpm_ev.many[EV_DS_STALL] = EVT_W'(|(ds_v & ~dp_go));
    hpm_ev.many[EV_TRAP] = EVT_W'(tr_v);
    hpm_ev.many[EV_IRQ] = EVT_W'(tr_v & tr_int);
    hpm_ev.many[EV_LD_CANCEL] = EVT_W'(|cancel);
    hpm_ev.many[EV_ORDER] = EVT_W'(pe_replay);
    if (!x_wfi) begin
      hpm_ev.many[EV_SLOTS] = EVT_W'(DW);
      hpm_ev.many[EV_SLOTS_DISP] = n_go;
      hpm_ev.many[EV_SLOTS_REC] = {EVT_W{l_rec}} & n_lost;
      hpm_ev.many[EV_SLOTS_BE] = {EVT_W{l_be}} & n_lost;
      hpm_ev.many[EV_SLOTS_MEM] = {EVT_W{l_be & (x_ld | x_sb)}} & n_lost;
      hpm_ev.many[EV_SLOTS_FE] = {EVT_W{~l_rec & ~l_be}} & n_lost;
    end
    hpm_ev.many[EV_STARTED] = n_st;
    hpm_ev.many[EV_MSHR_SUM] = EVT_W'($countones(ev_dcu.ms));
    hpm_ev.many[EV_BUS_RD_SUM] = EVT_W'(ev_bus.rd_n);
    hpm_ev.many[EV_BR_RET] = EVT_W'($countones(ev_rob.br));
    for (int n = 0; n < NBR; n++)
    hpm_ev.many[EV_BR_COND] = hpm_ev.many[EV_BR_COND] + EVT_W'(br_cd[n]);
    hpm_ev.many[EV_FP_RET] = EVT_W'($countones(ev_rob.fp));
    hpm_ev.many[EV_LD_MISS] = EVT_W'($countones(ev_ls.ld_miss));
    hpm_ev.many[EV_LD_FWD] = EVT_W'($countones(ev_ls.ld_fwd));
    hpm_ev.many[EV_DTLB_LD] = EVT_W'($countones(ev_ls.tlb_ld));
    hpm_ev.many[EV_RETURN] = EVT_W'($countones(ev_rob.ret));
    // front end
    hpm_ev.one[EV_FETCH] = ev_fe.fetch;
    hpm_ev.one[EV_IC_PF] = ev_fe.pf;
    hpm_ev.one[EV_IC_WAIT] = ev_fe.ic_wait;
    hpm_ev.one[EV_IC_NOBUF] = ev_fe.ic_nobuf;
    hpm_ev.one[EV_IB_FULL] = ev_fe.ib_full;
    hpm_ev.one[EV_ITLB_MISS] = ev_fe.tlb;
    hpm_ev.one[EV_ITLB_WAIT] = ev_fe.tlb_wait;
    hpm_ev.one[EV_PRED_FIX] = ev_fe.fix;
    hpm_ev.one[EV_DEC_REDIR] = dc_rd.valid;
    hpm_ev.one[EV_BTB_MISS] = (|br_misp) & br_tk[br_sel] & ~br_up[br_sel].way_v;
    hpm_ev.one[EV_MISP_DIR] = (|br_misp) & mp_cnd;
    hpm_ev.one[EV_MISP_RET] = (|br_misp) & ~mp_cnd & mp_ret;
    hpm_ev.one[EV_MISP_IND] = (|br_misp) & ~mp_cnd & ~mp_ret;
    // issue and execution
    for (int k = 0; k < 5; k++) hpm_ev.one[EV_START_0+k] = n_st == EVT_W'(k);
    hpm_ev.one[EV_START_0+5] = n_st >= EVT_W'(5);
    hpm_ev.one[EV_ROB_FULL] = x_rob & ~x_kill;
    hpm_ev.one[EV_IQI_FULL] = x_iqi & ~x_kill;
    hpm_ev.one[EV_IQM_FULL] = x_iqm & ~x_kill;
    hpm_ev.one[EV_IQF_FULL] = x_iqf & ~x_kill;
    hpm_ev.one[EV_LQ_FULL] = x_lq & ~x_kill;
    hpm_ev.one[EV_SQ_FULL] = x_sq & ~x_kill;
    hpm_ev.one[EV_NO_REG] = x_nr & ~x_kill;
    hpm_ev.one[EV_NO_SNAP] = x_ns & ~x_stall & ~x_kill;
    hpm_ev.one[EV_DIV_BUSY] = dv_busy;
    hpm_ev.one[EV_FDIV_BUSY] = fd_act;
    // memory
    hpm_ev.one[EV_LD_RETRY] = ev_ls.retry;
    hpm_ev.more[EVX_LD_WAIT_ST] = EVT_W'($countones(ev_ls.wait_st));
    hpm_ev.more[EVX_LD_WAIT_STA] = EVT_W'($countones(ev_ls.wait_sta));
    hpm_ev.one[EV_MISS_WAIT] = ev_dcu.full;
    hpm_ev.more[EVX_DTLB_ST] = EVT_W'(ev_ls.tlb_st);
    hpm_ev.one[EV_STLB_I] = ev_mm.l2i;
    hpm_ev.one[EV_STLB_D] = ev_mm.l2d;
    hpm_ev.one[EV_WALK_I] = ev_mm.wki;
    hpm_ev.one[EV_WALK_D] = ev_mm.wkd;
    hpm_ev.one[EV_WALK_CYC] = ev_mm.walk;
    hpm_ev.one[EV_DC_MISS_ST] = ev_dcu.miss_st;
    hpm_ev.one[EV_DC_PF] = ev_dcu.pf;
    hpm_ev.more[EVX_DC_PF_USE] = EVT_W'($countones(ev_dcu.pf_use));
    hpm_ev.one[EV_DC_WB] = ev_bus.wr_d;
    hpm_ev.one[EV_SB_FULL] = ev_ls.sb_full;
    hpm_ev.one[EV_SB_JOIN] = ev_dcu.sb_join;
    // miss registers and bus
    hpm_ev.one[EV_MSHR_BUSY] = |ev_dcu.ms;
    hpm_ev.one[EV_MSHR_FULL] = &ev_dcu.ms;
    hpm_ev.one[EV_EVB_FULL] = ev_dcu.evb_full;
    hpm_ev.one[EV_BUS_RD] = ev_bus.rd_i | ev_bus.rd_d | ev_bus.rd_u;
    hpm_ev.one[EV_BUS_RD_I] = ev_bus.rd_i;
    hpm_ev.one[EV_BUS_RD_D] = ev_bus.rd_d;
    hpm_ev.one[EV_UC_RD] = ev_bus.rd_u;
    hpm_ev.one[EV_BUS_RBEAT] = ev_bus.rbeat;
    hpm_ev.one[EV_BUS_RD_BUSY] = |ev_bus.rd_n;
    hpm_ev.one[EV_BUS_AR_WAIT] = ev_bus.ar_wait;
    hpm_ev.one[EV_BUS_WR] = ev_bus.wr_d | ev_bus.wr_u;
    hpm_ev.one[EV_UC_WR] = ev_bus.wr_u;
    hpm_ev.one[EV_BUS_WBEAT] = ev_bus.wbeat;
    hpm_ev.one[EV_BUS_W_WAIT] = ev_bus.w_wait;
    // retirement and system
    hpm_ev.one[EV_NO_RET] = ~c_v[0];
    hpm_ev.one[EV_ROB_EMPTY] = ev_rob.empty;
    hpm_ev.one[EV_HEAD_LD] = x_ld;
    hpm_ev.one[EV_PAGE_FAULT] = tr_v & ev_trap & ((ev_cause == EXC_IPAGE) | (ev_cause == EXC_LPAGE) | (ev_cause == EXC_SPAGE));
    hpm_ev.one[EV_AMO] = ev_ls.amo;
    hpm_ev.one[EV_SC_FAIL] = ev_ls.sc_fail;
    hpm_ev.more[EVX_FENCE] = EVT_W'(ev_ls.fence);
    hpm_ev.one[EV_CSR] = x_csr & ~ex_csr.v;
    hpm_ev.one[EV_WFI_CYC] = wfi_idle;
    hpm_ev.one[EV_RESTART] = ev_rob.restart;
    hpm_ev.one[EV_SFENCE] = (sst == SY_ACT) & (sop == SYS_SFENCE);
    hpm_ev.one[EV_FENCE_I] = fencei;
    hpm_ev.one[EV_XRET] = ev_xret;
    hpm_ev.one[EV_INT_WAIT] = int_pend;
    hpm_ev.more[EVX_CBO] = EVT_W'(ev_ls.cbo);
  end

  // ==================================================================== trace
  assign trace_trap  = tr_v;
  assign trace_dbg   = ev_park & ~dbg;
  assign trace_int   = tr_int;
  assign trace_cause = tr_cause;
  assign trace_epc   = {{24{ev_pc[VAW-1]}}, ev_pc};
  // sizes that the logic cannot do
  if (DW != 1 && DW != 2 && DW != 4) begin : g_e1
    $error("LV_ISSUE has to be 1, 2 or 4");
  end
  if (SQ_N < 4 || SQ_N < 2 * DW || SQ_N != 2 ** SQ_W) begin : g_e2
    $error("LV_SQ_N has to be a power of two, at least 4 and twice LV_ISSUE");
  end
  if (DEP_N < 8 || DEP_N > 512 || DEP_N != 2 ** DEP_W) begin : g_invalid_dependence_table_size
    $error("LV_DEP_N has to be 0 or a power of two from 8 to 512");
  end
  if (ROB_N < 4 || ROB_N < 2 * DW || ROB_N > 256 || ROB_N != 2 ** ROB_W) begin : g_e6
    $error("LV_ROB_N has to be a power of two from 4 to 256, at least twice LV_ISSUE");
  end
  if (LQ_N < 8 || LQ_N < 2 * DW || LQ_N != 2 ** LQ_W) begin : g_e5
    $error("LV_LQ_N has to be a power of two, at least 8");
  end
  if (SB_ON && (WB_N < 2 || WB_N > 64 || WB_N != 2 ** WB_W)) begin : g_e4
    $error("LV_SB_N has to be 0 or a power of two from 2 to 64");
  end
  if (BTB_N < 64 || BTB_N > 16384 || BTB_N != 2 ** $clog2(BTB_N)) begin : g_e3
    $error("LV_BTB_N has to be 0 or a power of two from 64 to 16384");
  end
  if (NPI < 48 || NPI > 128 || NPI % 16 != 0 || NPF < 48 || NPF > 128 || NPF % 16 != 0) begin : g_e7
    $error("LV_NPI and LV_NPF have to be multiples of 16 from 48 to 128");
  end
  if (TG_N < 4 || TG_N > 6 || TG_WT > 8 || GHR_W < 32 || GHR_W > 256) begin : g_e18
    $error("LV_TG_N has to be 4 to 6, LV_TG_AGE 0 to 8, LV_GHR_W 32 to 256");
  end
  if (NSNAP < 4 || NSNAP != 2 ** SNW) begin : g_e8
    $error("LV_NSNAP has to be a power of two, at least 4");
  end
  if (NLP != 1 && NLP != 2) begin : g_e9
    $error("LV_NLP has to be 1 or 2");
  end
  if (NFP != 1 && NFP != 2) begin : g_e20
    $error("LV_NFP has to be 1 or 2");
  end
  if (NSP > 1) begin : g_e12
    $error("LV_NSP has to be 0 or 1");
  end
  if (PMP_N < 1 || PMP_N > 64) begin : g_e10
    $error("LV_PMP_N has to be 1 to 64");
  end
  if (HPM_N < 1 || HPM_N > 29) begin : g_e17
    $error("LV_HPM_N has to be 1 to 29");
  end
  if (IC_WAYS != 2 ** $clog2(IC_WAYS)) begin : g_e11
    $error("LV_IC_WAYS has to be a power of two");
  end
  if (DC_WAYS != 4 && DC_WAYS != 8 && DC_WAYS != 16) begin : g_e19
    $error("LV_DC_WAYS has to be 4, 8 or 16");
  end
  if (NMSHR != 4 && NMSHR != 8 && NMSHR != 16) begin : g_e13
    $error("LV_MSHR_N has to be 4, 8 or 16");
  end
  if (NEV != 2 && NEV != 4) begin : g_e14
    $error("LV_EV_N has to be 2 or 4");
  end
  if ((NFB != 2 && NFB != 4) || IC_PF < 1 || IC_PF >= NFB) begin : g_e15
    $error("LV_IC_FB_N has to be 2 or 4, LV_IC_PF_N at least 1 and smaller");
  end
  if (PS_N < 2 || PS_N != 2 ** $clog2(
          PS_N
      ) || PS_DEG < 1 || PS_DEG > 15 || PS_FREE < 1 || PS_FREE >= NMSHR) begin : g_e16
    $error(
        "LV_PS_N has to be a power of two from 2 on, LV_PS_DEG 1 to 15, LV_PS_FREE at least 1 and smaller than LV_MSHR_N"
    );
  end

`ifndef SYNTHESIS
  a_fits :
  assert property (@(posedge clk) disable iff (!rst_n) (ds_vr == ds_v) && (ds_rdy == &(~ds_v | cgo)));
  for (genvar c = 0; c < NCN; c++) begin : g_cnq
    a_copy :
    assert property (@(posedge clk) disable iff (!rst_n) cnq[c] == cancel);
  end
  // OOO = 0: as long as an instruction waits in a queue, or has gone back to it, no younger one may have been issued
  if (!OOO) begin : g_aio
    logic [NQ-1:0][ROB_N-1:0] uq;  // waits in this queue, for each ROB entry
    logic [ROB_N-1:0] inq, un;  // uses a queue; waits
    for (genvar k = 0; k < NIQ; k++) begin : g_u
      always_comb begin
        uq[k] = '0;
        for (int i = 0; i < IQ_INT_N; i++)
        if (g_iq[k].u_q.val[i] & ~g_iq[k].u_q.isd[i]) uq[k][g_iq[k].u_q.rob[i][ROB_W-1:0]] = 1'b1;
      end
    end
    always_comb begin
      uq[NIQ] = '0;
      un = '0;
      for (int i = 0; i < IQ_MEM_N; i++)
      if (u_iqm.val[i] & ~u_iqm.isd[i]) uq[NIQ][u_iqm.rob[i][ROB_W-1:0]] = 1'b1;
      for (int k = 0; k < NQ; k++) un |= uq[k];
    end
    for (genvar n = 0; n < NFP; n++) begin : g_uf
      always_comb begin
        uq[NIQ+1+n] = '0;
        for (int i = 0; i < IQ_FP_N; i++)
        if (g_iqf[n].u_q.val[i] & ~g_iqf[n].u_q.isd[i]) uq[NIQ+1+n][g_iqf[n].u_q.rob[i][ROB_W-1:0]] = 1'b1;
      end
    end
    always_ff @(posedge clk)
      for (int s = 0; s < DW; s++)
        if (dp_go[s]) inq[dp_rob[s][ROB_W-1:0]] <= q[s] != Q_NONE;
    // from the oldest instruction on: those that wait, and those that have been issued
    logic [ROB_N-1:0] q_wt, q_is;
    rob_t q_n;
    assign q_n = dp_rob[0] - rob_head;
    assign q_wt = ROB_N'({un, un} >> rob_head[ROB_W-1:0]);
    assign q_is = ROB_N'({inq & ~un, inq & ~un} >> rob_head[ROB_W-1:0]) & ((ROB_N'(1) << q_n) - 1'b1);
    // ~(q_wt ^ (q_wt - 1)): everything behind the first one that waits
    a_io :
    assert property (@(posedge clk) disable iff (!rst_n) (q_is & ~(q_wt ^ (q_wt - 1'b1))) == '0)
    else $error("an instruction was issued before an older one");
  end
  // the early match at dispatch must equal a comparison with the wakeup nets
  function automatic logic [LDVW:0] wk_hit(input ptag_t t, input wake_t [NIQ-1:0] w);
    wk_hit = '0;
    for (int k = 0; k < NIQ; k++) if (w[k].v && w[k].tag == t) wk_hit |= {1'b1, w[k].ldv};
  endfunction
  for (genvar k = 0; k < NWK; k++) begin : g_wk1
    for (genvar j = 0; j < k; j++) begin : g_wk2
      a_wk1 :
      assert property (@(posedge clk) disable iff (!rst_n) !(wkq[k].v && wkq[j].v && wkq[k].tag == wkq[j].tag && wkq[k].tag != '0))
      else $error("two wakeups with one tag");
    end
  end
  for (genvar k = 0; k < NWI; k++) begin : g_w1i
    for (genvar j = 0; j < k; j++) begin : g_w1j
      a_w1 :
      assert property (@(posedge clk) disable iff (!rst_n) !(wbi[k].v && wbi[j].v && wbi[k].p == wbi[j].p && wbi[k].p != '0))
      else $error("two results for one integer register");
    end
  end
  for (genvar k = 0; k < NWF; k++) begin : g_w1f
    for (genvar j = 0; j < k; j++) begin : g_w1j
      a_w1 :
      assert property (@(posedge clk) disable iff (!rst_n) !(wbf[k].v && wbf[j].v && wbf[k].p == wbf[j].p))
      else $error("two results for one FP register");
    end
  end
  for (genvar n = 1; n < NFP; n++) begin : g_fany
    a_fany :
    assert property (@(posedge clk) disable iff (!rst_n) sf_v[n] |-> fp_any(sf_p[n].op, sf_p[n].rd_fp, 1'b0) && !(sf_t[n][0] != '0 && !sf_t[n][0][PRW]))
    else $error("an operation that only FP pipe 0 has");
  end
  // branch unit against the direct comparisons; a predicted target that is not canonical always counts as wrong
  for (genvar n = 0; n < NBR; n++) begin : g_ckb
    logic ck_tk, ck_ms;
    always_comb begin
      case (e_p[n].op[2:0])
        3'd0:    ck_tk = e_a[n] == e_b[n];
        3'd1:    ck_tk = e_a[n] != e_b[n];
        3'd4:    ck_tk = $signed(e_a[n]) < $signed(e_b[n]);
        3'd5:    ck_tk = $signed(e_a[n]) >= $signed(e_b[n]);
        3'd6:    ck_tk = e_a[n] < e_b[n];
        default: ck_tk = e_a[n] >= e_b[n];
      endcase
      if (e_p[n].op[3]) ck_tk = 1'b1;
      ck_ms = e_p[n].op[3] ? ~e_bi[n].taken | (e_bi[n].target != btgt[n]) | (e_bi[n].target[VAW-1] != e_bi[n].target[VAW-2]) : ck_tk != e_bi[n].taken;
    end
    a_bru :
    assert property (@(posedge clk) disable iff (!rst_n) (x_ok[n] && e_p[n].fu == FU_BRU) |-> (btaken[n] == ck_tk && misp[n] == ck_ms))
    else $error("branch unit differs from the direct comparison");
  end
  for (genvar s = 0; s < DW; s++) begin : g_tgt
    vpc_t im;
    assign im = {{8{rn_d[s].imm[31]}}, rn_d[s].imm};
    a_tgt :
    assert property (@(posedge clk) disable iff (!rst_n) rn_v[s] |-> sum_is(
        rn_d[s].pc, im, rn_d[s].bi.target
    ) == (rn_d[s].pc + im == rn_d[s].bi.target))
    else $error("branch target check differs");
  end
  for (genvar s = 0; s < DW; s++) begin : g_early_s
    for (genvar k = 0; k < 3; k++) begin : g_early_k
      a_early :
      assert property (@(posedge clk) ds_v[s] |-> ent_all(
          tf[s][k], qg, qp, ql
      ) == wk_hit(
          tf[s][k], wk[NIQ-1:0]
      ))
      else $error("early wakeup match differs");
    end
  end
  for (genvar s = 0; s < DW; s++) begin : g_twd
    assign trace_wd[s] = trace[s].rd_fp ? u_frf.mem[trace[s].pd[FPW-1:0]] : u_irf.mem[trace[s].pd[IPW-1:0]];
  end
`else
  assign trace_wd = '0;
`endif
  assign perf = {
    (NLP > 1) & ag_v[NLP-1],
    (|(ds_v & ~dp_go)),
    (rn_v != 0 && (killing || !(|rn_take))),
    (d_v == 0),
    |cancel,
    pe_replay,
    dc_rd.valid,
    |br_misp,
    |br_v,
    ev_walk,
    ev_dc,
    ev_ic
  };
  wire unused = &{1'b0, c_ffv, ev_v, occm_u, e0_p.pc};
endmodule
