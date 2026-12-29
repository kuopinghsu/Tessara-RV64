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
// tb_top : simulation wrapper around lv_core
//
// Connects behavioural SRAM models (sram_model.sv) to the sram_* ports of the core, flattens the
// trace port for the C++ side (tb.cpp, cosim.cpp) and holds the protocol assertions that are only
// meaningful in simulation.
// ============================================================================
module tb_top import lv_pkg::*; (
  input  logic          clk, rst_n,
  input  logic [39:0]   boot_pc, dram_end,
  input  logic [63:0]   mtime,
  input  logic          irq_msip, irq_mtip, irq_meip, irq_seip,
  output logic          wfi_idle,
  output logic          arvalid, input logic arready, output logic [39:0] araddr, output logic [AXI_IDW-1:0] arid,
  output logic [7:0]    arlen, output logic [2:0] arsize, output logic [1:0] arburst,
  input  logic          rvalid, output logic rready, input logic [127:0] rdata, input logic [AXI_IDW-1:0] rid,
  input  logic [1:0]    rresp, input logic rlast,
  output logic          awvalid, input logic awready, output logic [39:0] awaddr, output logic [AXI_IDW-1:0] awid,
  output logic [7:0]    awlen, output logic [2:0] awsize, output logic [1:0] awburst,
  output logic          wvalid, input logic wready, output logic [127:0] wdata, output logic [15:0] wstrb, output logic wlast,
  input  logic          bvalid, output logic bready, input logic [AXI_IDW-1:0] bid, input logic [1:0] bresp,
  // commit
  output logic [3:0]    c_v, c_rdv, c_fp, c_rvc,       // [DW-1:0] are used
  output logic [3:0]    c_misp,       // branch that was predicted wrong, see --btrace
  output logic [4:0]    c_rd   [0:3],
  output logic [63:0]   c_pc   [0:3],
  output logic [63:0]   c_wd   [0:3],
  output logic [31:0]   c_inst [0:3],
  output logic          tr_v, tr_int, output logic [4:0] tr_cause, output logic [63:0] tr_epc,
  output logic          st_v, output logic [39:0] st_pa, output logic [7:0] st_mask, output logic [63:0] st_data,
  output logic [1:0]    prv,
  output logic [11:0]   perf,
  output logic [3:0]    nstart,       // instructions that leave the queues in this cycle
  output logic [6:0]    pmp_n,        // number of PMP entries, for the reference model
  output logic [4:0]    hpm_n,        // number of event counters, for the reference model
  output logic [2:0]    dw,           // instructions per cycle
  output logic [63:0]   evs    [0:127],  // how often each event has happened outside of debug mode, see lv_pkg.sv
  // debugging
  input  logic          dbg_rst_n, jtag_tck, jtag_tms, jtag_tdi, jtag_trst_n,
  output logic          jtag_tdo, ndmreset, dbg_clk_req,
  output logic          dbg_in,       // debug mode is entered at tr_epc
  output logic          dbg,          // debug mode
  output logic          xtval_v,      // the values below are known
  output logic [63:0]   mtval, stval
);
  assign pmp_n = 7'(PMP_N);
  assign hpm_n = 5'(HPM_N);
  assign dw    = 3'(DW);
  // ------------------------------------------------- SRAM macros of the core
  ic_tag_req_t ic_tag_req;
  ic_tag_rd_t  ic_tag_rd;
  ic_dat_req_t ic_dat_req;
  ic_dat_rd_t  ic_dat_rd;
  dc_tag_req_t [NLP-1:0] dc_tag_req;      // one copy of the D-cache arrays for each load port
  dc_tag_rd_t  [NLP-1:0] dc_tag_rd;
  dc_dat_req_t [NLP-1:0] dc_dat_req;
  dc_dat_rd_t  [NLP-1:0] dc_dat_rd;
  stlb_req_t   stlb_req;
  stlb_rd_t    stlb_rd;
  btb_req_t    btb_req;
  btb_rd_t     btb_rd;
  bht_req_t    bht_req;
  bht_rd_t     bht_rd;
  tage_req_t   tage_req;
  tage_rd_t    tage_rd;
  sram_1rw #(.DEPTH(SETS), .WIDTH(IC_WAYS*TAG_W), .GRAN(TAG_W)) u_ic_tag (
    .clk, .en(ic_tag_req.en), .we(ic_tag_req.we), .wmask(ic_tag_req.wmask), .addr(ic_tag_req.addr),
    .wdata(ic_tag_req.wdata), .rdata(ic_tag_rd));
  for (genvar w = 0; w < IC_WAYS; w++) begin : g_ic_way
    for (genvar b = 0; b < FSB; b++) begin : g_bk
      sram_1rw #(.DEPTH(SETS*4/FSB), .WIDTH(128), .GRAN(128)) u_ic_dat (
        .clk, .en(ic_dat_req.en[b][w]), .we(ic_dat_req.we), .wmask(1'b1), .addr(ic_dat_req.addr[b]),
        .wdata(ic_dat_req.wdata), .rdata(ic_dat_rd[b][w]));
    end
  end
  for (genvar c = 0; c < NLP; c++) begin : g_dc_copy
    sram_1rw #(.DEPTH(SETS), .WIDTH(DC_WAYS*DTG_W), .GRAN(DTG_W)) u_dc_tag (
      .clk, .en(dc_tag_req[c].en), .we(dc_tag_req[c].we), .wmask(dc_tag_req[c].wmask), .addr(dc_tag_req[c].addr),
      .wdata(dc_tag_req[c].wdata), .rdata(dc_tag_rd[c]));
    for (genvar w = 0; w < DC_WAYS; w++) begin : g_dc_way
      sram_1rw #(.DEPTH(SETS*4), .WIDTH(128), .GRAN(8)) u_dc_dat (
        .clk, .en(dc_dat_req[c].en[w]), .we(dc_dat_req[c].we[w]), .wmask(dc_dat_req[c].wmask), .addr(dc_dat_req[c].addr),
        .wdata(dc_dat_req[c].wdata), .rdata(dc_dat_rd[c][w]));
    end
  end
  sram_1rw #(.DEPTH(STLB_SETS), .WIDTH(STLB_WAYS*STLB_EW), .GRAN(STLB_EW)) u_stlb (
    .clk, .en(stlb_req.en), .we(stlb_req.we), .wmask(stlb_req.wmask), .addr(stlb_req.addr),
    .wdata(stlb_req.wdata), .rdata(stlb_rd));
  for (genvar b = 0; b < FSB; b++) begin : g_bp
    if (!BTB_ON) begin : g_nobtb assign btb_rd[b] = '0; end
    for (genvar w = 0; w < (BTB_ON ? 2 : 0); w++) begin : g_btb_way
      sram_1r1w #(.DEPTH(BTB_SETS), .WIDTH(BTB_EW), .GRAN(BTB_EW)) u_btb (
        .clk, .ren(btb_req.ren), .raddr(btb_req.raddr[b]), .rdata(btb_rd[b][w]),
        .wen(btb_req.wen[b][w]), .wmask(1'b1), .waddr(btb_req.waddr), .wdata(btb_req.wdata));
    end
    sram_1r1w #(.DEPTH(1 << BHT_IW), .WIDTH(8), .GRAN(2)) u_bht (
      .clk, .ren(bht_req.ren), .raddr(bht_req.raddr[b]), .rdata(bht_rd[b]),
      .wen(bht_req.wen[b]), .wmask(bht_req.wmask), .waddr(bht_req.waddr), .wdata(bht_req.wdata));
    for (genvar t = 0; t < TG_N; t++) begin : g_tage
      sram_1r1w #(.DEPTH(1 << TG_IW), .WIDTH($bits(tge_t)), .GRAN($bits(tge_t))) u_tage (
        .clk, .ren(tage_req.ren), .raddr(tage_req.raddr[b][t]), .rdata(tage_rd[b][t]),
        .wen(tage_req.wen[b][t]), .wmask(1'b1), .waddr(tage_req.waddr[t]), .wdata(tage_req.wdata[t]));
    end
  end

  trace_t [DW-1:0]     t;
  logic [DW-1:0][63:0] wd;
  dbg_req_t dreq;
  dbg_rsp_t drsp;
  logic     tdo_oe;
  lv_dbg u_dbg (.clk, .rst_n(dbg_rst_n), .core_rst_n(rst_n), .tck(jtag_tck), .tms(jtag_tms), .tdi(jtag_tdi), .trst_n(jtag_trst_n),
    .tdo(jtag_tdo), .tdo_oe, .ndmreset, .clk_req(dbg_clk_req), .req(dreq), .rsp(drsp));
  assign dbg = drsp.halted;
  lv_core dut (
    .clk, .rst_n, .boot_pc, .dram_end, .mtime, .irq_msip, .irq_mtip, .irq_meip, .irq_seip, .wfi_idle, .dbg_req(dreq), .dbg_rsp(drsp),
    .m_arvalid(arvalid), .m_arready(arready), .m_araddr(araddr), .m_arid(arid), .m_arlen(arlen), .m_arsize(arsize), .m_arburst(arburst),
    .m_rvalid(rvalid), .m_rready(rready), .m_rdata(rdata), .m_rid(rid), .m_rresp(rresp), .m_rlast(rlast),
    .m_awvalid(awvalid), .m_awready(awready), .m_awaddr(awaddr), .m_awid(awid), .m_awlen(awlen), .m_awsize(awsize), .m_awburst(awburst),
    .m_wvalid(wvalid), .m_wready(wready), .m_wdata(wdata), .m_wstrb(wstrb), .m_wlast(wlast),
    .m_bvalid(bvalid), .m_bready(bready), .m_bid(bid), .m_bresp(bresp),
    .sram_ic_tag_req(ic_tag_req), .sram_ic_tag_rd(ic_tag_rd),
    .sram_ic_dat_req(ic_dat_req), .sram_ic_dat_rd(ic_dat_rd),
    .sram_dc_tag_req(dc_tag_req), .sram_dc_tag_rd(dc_tag_rd),
    .sram_dc_dat_req(dc_dat_req), .sram_dc_dat_rd(dc_dat_rd),
    .sram_stlb_req(stlb_req), .sram_stlb_rd(stlb_rd),
    .sram_btb_req(btb_req), .sram_btb_rd(btb_rd),
    .sram_bht_req(bht_req), .sram_bht_rd(bht_rd),
    .sram_tage_req(tage_req), .sram_tage_rd(tage_rd),
    .trace(t), .trace_wd(wd), .trace_trap(tr_v), .trace_int(tr_int), .trace_dbg(dbg_in), .trace_cause(tr_cause), .trace_epc(tr_epc),
    .trace_st_v(st_v), .trace_st_pa(st_pa), .trace_st_mask(st_mask), .trace_st_data(st_data), .perf);
`ifdef LV_GATES
  assign prv = 2'd3;                    // the synthesised core has no names inside
  assign c_misp = '0;
  assign nstart = '0;
  assign {xtval_v, mtval, stval} = '0;
  always_comb for (int k = 0; k < EVT_N; k++) evs[k] = '0;
`else
  // ------------------------------------------------------- performance events
  // sums of all events, which tb.cpp compares with what it counts itself
  logic [EVT_N-1:0][EVT_W-1:0] ev_a;  // of this cycle
  always_comb
    for (int k = 0; k < EVT_N; k++) ev_a[k] = evt_num(dut.hpm_ev, EVT_S'(k));
  always_ff @(posedge clk)
    for (int k = 0; k < EVT_N; k++) evs[k] <= !rst_n ? '0 : dut.dbg ? evs[k] : evs[k] + 64'(ev_a[k]);
  // every counter again, straight from its definition.  What happens in cycle c is chosen with the registers of c + 1 and is in the
  // counter in c + 3; what has happened before a write of the counter is not in it.
  logic [EVT_N-1:0][EVT_W-1:0] ck_a;
  logic [1:0] ck_prv;
  logic ck_on;
  logic [HPM_N-1:0][EVT_W-1:0] ck_i;
  logic [HPM_N-1:0][63:0] ck_c;
  logic [HPM_N-1:0] ck_w;
  always_comb
    for (int i = 0; i < HPM_N; i++) ck_w[i] = dut.u_csr.we && dut.u_csr.ex_addr == 12'(32'hB03 + i);
  always_ff @(posedge clk)
    if (!rst_n) begin
      ck_a <= '0;
      ck_prv <= PRV_M;
      ck_on <= 1'b0;
      ck_i <= '0;
      ck_c <= '0;
    end else begin
      ck_a <= ev_a;
      ck_prv <= dut.prv;
      ck_on <= !dut.dbg;
      for (int i = 0; i < HPM_N; i++) begin
        logic [63:0] m;  // mhpmevent
        m = {dut.u_csr.hp_of[i], dut.u_csr.hp_md[i], 60'(dut.u_csr.hp_sel[i])};
        ck_i[i] <= (ck_on && !dut.u_csr.hp_ih[i] && !m[(ck_prv == PRV_M) ? 62 : (ck_prv == PRV_S) ? 61 : 60] && !ck_w[i]) ? ck_a[m[EVT_S-1:0]] : '0;
        ck_c[i] <= ck_w[i] ? dut.u_csr.wv : ck_c[i] + 64'(ck_i[i]);
      end
      a_hpm: assert (ck_c == dut.u_csr.hp_c) else $error("event counters differ from their definition");
      // the slots of dispatch: none without a reason, none with two
      a_slot: assert (6'(ev_a[EV_SLOTS]) == 6'(ev_a[EV_SLOTS_DISP]) + 6'(ev_a[EV_SLOTS_FE]) + 6'(ev_a[EV_SLOTS_BE]) + 6'(ev_a[EV_SLOTS_REC])
                      && ev_a[EV_SLOTS_MEM] <= ev_a[EV_SLOTS_BE]) else $error("slots of dispatch do not add up");
    end
  // branches that were predicted wrong, by their place in the reorder buffer
  logic [ROB_N-1:0] mis;
  always_ff @(posedge clk)
    for (int n = 0; n < NBR; n++) if (dut.br_v[n]) mis[dut.br_robn[n][ROB_W-1:0]] <= dut.br_misp[n];
  always_comb begin
    c_misp = '0;
    for (int k = 0; k < DW; k++) c_misp[k] = mis[dut.u_rob.h[k]];
  end
  assign prv = dut.prv;
  assign nstart = 4'($countones({dut.s_v, dut.sm_v, dut.sf_v}));
  assign {xtval_v, mtval, stval} = {1'b1, dut.u_csr.mtval, dut.u_csr.stval};
`endif
  always_comb
    for (int k = 0; k < 4; k++) begin
      {c_v[k], c_rdv[k], c_fp[k], c_rvc[k], c_rd[k], c_pc[k], c_inst[k], c_wd[k]} = '0;
      if (k < DW) begin
        {c_v[k], c_rdv[k], c_fp[k], c_rvc[k]} = {t[k%DW].v, t[k%DW].rd_v, t[k%DW].rd_fp, t[k%DW].rvc};
        c_rd[k] = t[k%DW].rd; c_pc[k] = t[k%DW].pc; c_inst[k] = t[k%DW].inst; c_wd[k] = wd[k%DW];
      end
    end

`ifndef LV_GATES
  // --------------------------------------------------------------- assertions
  /* verilator lint_off SYNCASYNCNET */
  always_ff @(posedge clk) if (rst_n) begin
    // each copy of the D-cache arrays has one port: loads and internal operations exclude each other
    a_dport: assert (!((|dut.u_lsu.u_dc.m1_rd) && (dut.u_lsu.u_dc.i1.ev || dut.u_lsu.u_dc.i1.fill || dut.u_lsu.u_dc.i1.w_v || dut.u_lsu.u_dc.i1.p_v)))
      else $error("D-cache port conflict");
    // the copies of the D-cache arrays are written together, and never while one is read
    a_dc_wr: assert (dc_tag_req[0].we == dc_tag_req[NLP-1].we && dc_dat_req[0].we == dc_dat_req[NLP-1].we
                     && (!dc_tag_req[0].we || dc_tag_req[0] == dc_tag_req[NLP-1]) && (dc_dat_req[0].we == '0 || dc_dat_req[0] == dc_dat_req[NLP-1]))
      else $error("D-cache copies written differently");
    // one result per FP result slot
    a_long:  assert (!(dut.m3_v && (dut.f2i_take || dut.cq_take || dut.dv_take))) else $error("long result port conflict");
    a_f2i:   assert (dut.f2i_cnt <= 3'd4) else $error("FP to integer FIFO overflow");
    a_ag:    assert (!(dut.ag_v[0] && dut.u_lsu.m1b[0].v) && !(dut.ag_v[SP] && dut.u_lsu.m1b[SP].v)) else $error("LSU issue slot conflict");
    a_kill:  assert (!((dut.kill.all || dut.kill.valid) && (|dut.dp_go))) else $error("dispatch during a kill");
  end

  // a line must never be present in two ways of a cache
  a_dc_dup: assert property (@(posedge clk) disable iff (!rst_n) (dut.u_lsu.u_dc.m3_v[0] | dut.u_lsu.u_dc.i3.p_v | dut.u_lsu.u_dc.i3.f_v) |-> $onehot0(dut.u_lsu.u_dc.hw[0])) else $error("D-cache line in two ways");
  a_dc_dup1: assert property (@(posedge clk) disable iff (!rst_n) dut.u_lsu.u_dc.m3_v[NLP-1] |-> $onehot0(dut.u_lsu.u_dc.hw[NLP-1])) else $error("D-cache line in two ways (copy 1)");
  // both copies of the D-cache give the same answer
  a_dc_copy: assert property (@(posedge clk) disable iff (!rst_n)
    ((&dut.u_lsu.u_dc.m3_v) && dut.u_lsu.u_dc.m3_pa[0] == dut.u_lsu.u_dc.m3_pa[NLP-1]) |->
    (dut.u_lsu.u_dc.hw[0] == dut.u_lsu.u_dc.hw[NLP-1] && (!dut.u_lsu.u_dc.m3_hit[0] || dut.u_lsu.u_dc.m3_data[0] == dut.u_lsu.u_dc.m3_data[NLP-1])))
    else $error("D-cache copies differ");
  a_ic_dup: assert property (@(posedge clk) disable iff (!rst_n) dut.u_fe.u_ic.f2_lookup |-> $onehot0(dut.u_fe.u_ic.hw)) else $error("I-cache line in two ways");
`endif

`ifdef LV_DEBUG
  // text trace of the memory pipeline, enabled with +memlog (TRACE=1 build)
  logic memlog;
  int   cyc;
  logic bplog;
  // bank 0 only
  logic [4:0] bplost;        // branch predictor writes dropped because the write buffer is full: {bht, tage[3:0]}
  assign bplost[4] = dut.u_fe.u_bpu.u_cw.v & dut.u_fe.u_bpu.u_cw.v1 & ~dut.u_fe.u_bpu.u_cw.pop;
  for (genvar g = 0; g < 4; g++) begin : g_bplost assign bplost[g] = dut.u_fe.u_bpu.g_tw[g].u_w.v & dut.u_fe.u_bpu.g_tw[g].u_w.v1 & ~dut.u_fe.u_bpu.g_tw[g].u_w.pop; end
  initial memlog = $test$plusargs("memlog") != 0;
  initial bplog = $test$plusargs("bplog") != 0;
  always_ff @(posedge clk) begin
    cyc <= rst_n ? cyc + 1 : 0;
    if (bplog && rst_n) begin
      if (dut.u_fe.u_bpu.f2_done) $display("%0d F2 pc%h tm%b ctr%b hit%b taken%b tgt%h ghr%h", cyc, dut.u_fe.u_bpu.f2_pc, dut.u_fe.u_bpu.tm[0], dut.u_fe.u_bpu.ctr[0], dut.u_fe.u_bpu.hit[0], dut.u_fe.u_bpu.taken, dut.u_fe.u_bpu.f2_meta.target, dut.u_fe.u_bpu.f2_ghr);
      if (|dut.u_fe.fix) $display("%0d FIX pc%h table taken%b off%0d next%h, right %b", cyc, dut.u_fe.u_bpu.f2_pc, dut.u_fe.u_bpu.f2_ntk, dut.u_fe.u_bpu.f2_noff, dut.u_fe.f1_pc, dut.u_fe.f2_sel);
      if (dut.u_fe.u_bpu.upd.valid) $display("%0d UPD inval%b way%b.%b pc%h ty%0d tgt%h", cyc, dut.u_fe.u_bpu.upd.inval, dut.u_fe.u_bpu.upd.way_v, dut.u_fe.u_bpu.upd.way, dut.u_fe.u_bpu.upd.pc, dut.u_fe.u_bpu.upd.ty, dut.u_fe.u_bpu.upd.target);
      if (dut.u_fe.u_bpu.trn.valid) $display("%0d TRN pc%h taken%b misp%b ctr%b th%b tu%b tc%h wv%b lost%b ghr%h", cyc, dut.u_fe.u_bpu.trn.pc, dut.u_fe.u_bpu.trn.taken, |dut.br_misp,
        dut.u_fe.u_bpu.trn.ctr, dut.u_fe.u_bpu.trn.th, dut.u_fe.u_bpu.trn.tu, dut.u_fe.u_bpu.trn.tc, dut.u_fe.u_bpu.wv, bplost & {dut.u_fe.u_bpu.cw_push, dut.u_fe.u_bpu.wv}, dut.u_fe.u_bpu.trn.ghr);
      if (dut.u_fe.u_bpu.rd.valid) $display("%0d REDIR ghr_v%b ghr%h pre%h", cyc, dut.u_fe.u_bpu.rd.ghr_v, dut.u_fe.u_bpu.rd.ghr, dut.u_fe.u_bpu.rd.ghr_pre);
    end
    if (memlog && rst_n) begin
      for (int p = 0; p < NLP; p++) if (dut.u_lsu.m3_alive[p])
        $display("%0d M3.%0d k%0d rob%0d lq%0d sq%0d va%h pa%h op%0d ok%b hit%b(hw%b) fwd%b sfv%b sfo%b tm%b xc%b data%h", cyc, p, dut.u_lsu.m3[p].k, dut.u_lsu.m3[p].rob,
          dut.u_lsu.m3[p].lq, dut.u_lsu.m3[p].sq, dut.u_lsu.m3[p].va, dut.u_lsu.m3_pa[p], dut.u_lsu.m3[p].op, dut.u_lsu.m3_ok[p], dut.u_lsu.dc_m3_hit[p], dut.u_lsu.u_dc.hw[p],
          dut.u_lsu.m3_fwd[p], dut.u_lsu.m3_sfv[p], dut.u_lsu.m3_sfo[p], dut.u_lsu.m3_tm[p], dut.u_lsu.m3_xc[p], dut.u_lsu.m3_res[p]);
      if (dut.u_lsu.enq_v && dut.u_lsu.enq_rdy) $display("%0d WB enq pa%h mask%b data%h", cyc, {dut.u_lsu.enq_pa, 3'b0}, dut.u_lsu.enq_mask, dut.u_lsu.enq_data);
      if (dut.u_lsu.u_dc.ev_miss) $display("%0d MSHR%0d alloc line%h", cyc, dut.u_lsu.u_dc.q_fid, {dut.u_lsu.u_dc.q_pa, 4'b0});
      if (dut.u_lsu.u_dc.r_valid) $display("%0d MSHR%0d beat%0d %h last%b", cyc, dut.u_lsu.u_dc.r_id, dut.u_lsu.u_dc.mptr[dut.u_lsu.u_dc.r_id], dut.u_lsu.u_dc.r_data, dut.u_lsu.u_dc.r_last);
      if (dut.u_lsu.u_dc.i1.fill) $display("%0d FILL m%0d set%0d way%0d beat%0d last%b", cyc, dut.u_lsu.u_dc.i1.m, dut.u_lsu.u_dc.i1.set, dut.u_lsu.u_dc.i1.way, dut.u_lsu.u_dc.i1.beat, dut.u_lsu.u_dc.i1.last);
      if (dut.u_lsu.u_dc.i1.ev) $display("%0d EVICT set%0d way%0d beat%0d", cyc, dut.u_lsu.u_dc.i1.set, dut.u_lsu.u_dc.i1.way, dut.u_lsu.u_dc.i1.beat);
      if (dut.u_lsu.u_dc.i1.w_v) $display("%0d WBWR pa%h way%0d mask%b data%h", cyc, {dut.u_lsu.u_dc.wadr[dut.u_lsu.u_dc.i1.w_e], 4'b0}, dut.u_lsu.u_dc.wway[dut.u_lsu.u_dc.i1.w_e], dut.u_lsu.u_dc.wmsk[dut.u_lsu.u_dc.i1.w_e], dut.u_lsu.u_dc.wdat[dut.u_lsu.u_dc.i1.w_e]);
      if (dut.kill.all) $display("%0d KILL all", cyc); else if (dut.kill.valid) $display("%0d KILL younger than rob%0d", cyc, dut.kill.rob);
      if (NSP != 0 && dut.u_lsu.m3_alive[SP])
        $display("%0d M3.S rob%0d sq%0d va%h pa%h op%0d tm%b xc%b", cyc, dut.u_lsu.m3[SP].rob, dut.u_lsu.m3[SP].sq, dut.u_lsu.m3[SP].va, dut.u_lsu.m3_pa[SP], dut.u_lsu.m3[SP].op,
          dut.u_lsu.m3_tm[SP], dut.u_lsu.m3_xc[SP]);
      if (dut.u_lsu.vv) $display("%0d ORDER violation store pa%h loads %b", cyc, dut.u_lsu.m4_pa[SP], dut.u_lsu.voh);
    end
  end
`endif
endmodule
