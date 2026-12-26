// ============================================================================
// lv_core : RV64GC dual-issue out-of-order core with one AXI4 master
//
//  F0 F1 F2 | D | RN | DS | IS | RR | EX ...      (see docs/architecture.md)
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
    output trace_t      [         1:0]       trace,
    output logic        [         1:0][63:0] trace_wd,
    output logic                             trace_trap,
    output logic                             trace_int,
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
  bpupd_t           bp_upd;
  bptrn_t           bp_trn;
  logic   [NLP-1:0] cancel;  // the load that entered M1 three cycles ago on this port has no result
  rob_t             rob_head;
  logic             rob_head_v;
  assign killing = kill.all | kill.valid;

  logic [1:0] prv;
  vmctx_t ivm, dvm;
  logic fs_off, tvm, tw, tsr, int_pend, wfi_wake;
  logic [2:0] frm;
  logic fencei, tlb_flush, pmp_upd;
  pmpe_t [PMP_N-1:0] pmp;

  wake_t [  NWK-1:0] wk;  // 0: ALU0 1: ALU1 2: load 3: long 4: FPU 5: FP load
  wbus_t [  NWI-1:0] wbi;  // integer write-back registers
  wbus_t [  NWF-1:0] wbf;  // FP write-back registers

  // ================================================================= frontend
  logic im_req, im_ack, im_done, mm_flt, im_fill;
  logic  [26:0] im_vpn;
  logic  [ 4:0] mm_cause;
  tlbe_t        mm_ent;
  logic [1:0] d_v, d_take;
  dec_t [1:0] d_o;
  logic i_arv, i_arr, i_arid, i_rv, i_rid, r_err, r_last, ev_ic;
  logic [PAW-1:0] i_ara;
  logic [  127:0] r_data;
  lv_frontend u_fe (
      .clk,
      .rst_n,
      .dram_end,
      .be_rd,
      .dc_rd,
      .bp_upd,
      .bp_trn,
      .prv,
      .vm(ivm),
      .fs_off,
      .frm,
      .tvm,
      .tw,
      .tsr,
      .pmp,
      .int_pend,
      .fencei,
      .tlb_flush,
      .mmu_req(im_req),
      .mmu_vpn(im_vpn),
      .mmu_ack(im_ack),
      .mmu_done(im_done),
      .mmu_flt(mm_flt),
      .mmu_cause(mm_cause),
      .mmu_fill(im_fill),
      .mmu_ent(mm_ent),
      .o_v(d_v),
      .o_d(d_o),
      .o_take(d_take),
      .ar_valid(i_arv),
      .ar_ready(i_arr),
      .ar_addr(i_ara),
      .ar_id(i_arid),
      .r_valid(i_rv),
      .r_id(i_rid),
      .r_data,
      .r_err,
      .r_last,
      .ev_icmiss(ev_ic),
      .ic_tag_req(sram_ic_tag_req),
      .ic_tag_rd(sram_ic_tag_rd),
      .ic_dat_req(sram_ic_dat_req),
      .ic_dat_rd(sram_ic_dat_rd),
      .btb_req(sram_btb_req),
      .btb_rd(sram_btb_rd),
      .bht_req(sram_bht_req),
      .bht_rd(sram_bht_rd),
      .tage_req(sram_tage_req),
      .tage_rd(sram_tage_rd)
  );

  // =================================================== RN: branch check, rename
  logic [1:0] rn_v, rn_take, rn_need, rn_vr, rn_sent, rn_sq;
  dec_t [1:0] rn_d, rn_dx;
  ren_t [1:0]  rn_o;
  redirect_t [1:0] rn_rd;
  bpupd_t [1:0]    rn_up;
  logic ds_rdy, rn_empty;
  // a + b == s without an adder: the carries that s implies must come out of the bits below
  function automatic logic sum_is(input vpc_t a, input vpc_t b, input vpc_t s);
    vpc_t c;
    c = (a & b) | ((a | b) & ~s);  // carry out of each bit, if the sum is s
    return (a ^ b ^ s) == {c[VAW-2:0], 1'b0};
  endfunction
  always_comb begin
    for (int s = 0; s < 2; s++) begin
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
      rn_rd[s].ghr_pre   = rn_d[s].bi.ghr;
      rn_rd[s].tix       = rn_d[s].bi.tix;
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
      end else if (rn_d[s].is_jal | (cond & rn_d[s].bi.taken)) begin
        rn_need[s] = ~rn_d[s].bi.taken | ~sum_is(rn_d[s].pc, {{8{rn_d[s].imm[31]}}, rn_d[s].imm},
                                                 rn_d[s].bi.target);
        rn_rd[s].ghr = hist_tk(rn_d[s].bi.ghr, brpc, tj);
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
    end
  end
  assign rn_vr[0] = rn_v[0] & ~rn_d[0].bogus;
  assign rn_vr[1] = rn_v[1] & ~rn_d[1].bogus;
  // The redirect goes out once, in the first cycle of the instruction in RN: it
  // does not wait for rename, so no stall reaches the fetch address.  A backend
  // redirect of the same or the next cycle overrides it.
  logic rn_fire0, rn_fire1;
  assign rn_fire0 = rn_v[0] & rn_need[0] & ~rn_sent[0];
  assign rn_fire1 = rn_v[1] & rn_need[1] & ~rn_sent[1] & ~(rn_v[0] & rn_need[0]);
  assign rn_sq[0] = rn_fire0 & rn_d[0].bogus;  // fetched again
  assign rn_sq[1] = rn_fire0 | (rn_fire1 & rn_d[1].bogus);
  // registered; younger instructions are kept out of RN in both cycles
  logic rn_fire;
  assign rn_fire = rn_fire0 | rn_fire1;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) dc_rd <= '0;
    else begin
      dc_rd <= rn_fire0 ? rn_rd[0] : rn_rd[1];
      dc_rd.valid <= rn_fire & ~killing & ~be_rd.valid;
    end

  logic br_v, br_misp;
  logic [SNW-1:0] br_snap;
  logic [1:0] c_v, c_rdv, c_fp, c_ld, c_st;
  logic [1:0][4:0] c_rd;
  logic [1:0][PRW-1:0] c_pd, c_pold, rnc_pd, rnc_po;
  logic [1:0] rnc_v, rnc_fp;
  logic [1:0][4:0] rnc_rd;
  logic            rnc_fl;
  lv_rename u_rn (
      .clk,
      .rst_n,
      .v(rn_vr),
      .d(rn_dx),
      .out_rdy(ds_rdy & ~killing),
      .s1_block((rn_v[0] & (rn_need[0] | rn_d[0].bogus))),
      .take(rn_take),
      .o(rn_o),
      .res_v(br_v),
      .res_snap(br_snap),
      .rec_v(kill.valid & ~kill.all),
      .rec_snap(br_snap),
      .flush(rnc_fl),
      .c_v(rnc_v),
      .c_fp(rnc_fp),
      .c_rd(rnc_rd),
      .c_pd(rnc_pd),
      .c_pold(rnc_po)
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

  assign rn_empty = &(~rn_v | rn_take);
  // every redirect flushes the instruction buffer, so what is taken from it in
  // that cycle does not matter
  assign d_take   = d_v & {2{rn_empty}};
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
      rn_sent <= rn_sent | {rn_fire1, rn_fire0};
    end
  always_ff @(posedge clk) if (rn_empty) rn_d <= d_o;

  // ============================================================= DS: dispatch
  logic [1:0] ds_v, dp_go;
  ren_t [1:0] ds;
  assign ds_rdy = &(~ds_v | dp_go);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ds_v <= '0;
    else if (killing) ds_v <= '0;
    else if (ds_rdy) ds_v <= rn_take;
    else ds_v <= ds_v & ~dp_go;
  always_ff @(posedge clk) if (ds_rdy) ds <= rn_o;
  // steering classes, decoded ahead
  typedef struct packed {
    logic ld, st, none, i0, i1, any, m, f;
  } dcl_t;  // i0/i1: this queue only; any: either
  dcl_t [1:0] dc;
  always_ff @(posedge clk)
    if (ds_rdy)
      for (int s = 0; s < 2; s++) begin
        fu_e fu;
        fu = rn_o[s].d.fu;
        dc[s].ld <= (fu == FU_LD);
        dc[s].st <= (fu == FU_ST) | (fu == FU_AMO) | (fu == FU_FENCE);
        dc[s].none <= (fu == FU_NONE) | (fu == FU_FENCE);
        dc[s].i0   <= (fu == FU_BRU) | (fu == FU_CSR) | (fu == FU_SYS) | ((fu == FU_ALU) & rn_o[s].d.use_pc);
        dc[s].i1 <= (fu == FU_MUL) | (fu == FU_DIV);
        dc[s].any <= (fu == FU_ALU) & ~rn_o[s].d.use_pc;
        dc[s].m <= (fu == FU_LD) | (fu == FU_ST) | (fu == FU_AMO);
        dc[s].f <= (fu == FU_FP);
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
      if (ldv_hit(ildv[i], cancel)) begin
        irdy_n[i] = 1'b0;
        ildv_n[i] = '0;
      end
      h = 1'b0;
      x = '0;
      for (int k = 0; k < NWK; k++)
      if (wkq[k].v && wkq[k].tag == {1'b0, PRW'(i)}) begin
        h = 1'b1;
        x |= wk_age(wkq[k], cancel);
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
      if (ldv_hit(fldv[i], cancel)) begin
        frdy_n[i] = 1'b0;
        fldv_n[i] = '0;
      end
      h = 1'b0;
      x = '0;
      for (int k = 0; k < NWK; k++)
      if (wkq[k].v && wkq[k].tag == {1'b1, PRW'(i)}) begin
        h = 1'b1;
        x |= wk_age(wkq[k], cancel);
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
      for (int s = 0; s < 2; s++)
      if (rn_take[s] && rn_d[s].rd_v) begin
        if (rn_d[s].rd_fp) begin
          frdy[rn_o[s].pd[FPW-1:0]] <= 1'b0;
          fwr[rn_o[s].pd[FPW-1:0]]  <= 1'b0;
          fldv[rn_o[s].pd[FPW-1:0]] <= '0;
        end else begin
          irdy[rn_o[s].pd[IPW-1:0]] <= 1'b0;
          iwr[rn_o[s].pd[IPW-1:0]]  <= 1'b0;
          ildv[rn_o[s].pd[IPW-1:0]] <= '0;
        end
      end
    end
  end
  // The single-cycle wakeups wk[0] and wk[1] come out of the selection.  Dispatch does
  // not wait for them: it compares its tags with all entries of both integer queues
  // while the selection is running and then only combines the result with the grants.
  logic [IQ_INT_N-1:0] g0, g1;
  intp_t [IQ_INT_N-1:0] ep0, ep1;
  logic [IQ_INT_N-1:0][LDVW-1:0] el0, el1;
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
  // State of a source in the next cycle: {ready, ldv}.  The table is read with the
  // registered tag; wakeups of the last and of this cycle are compared directly.
  // e: wakeups by the integer queues.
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
    for (int k = 2; k < NWK; k++)
    if (w[k].v && w[k].tag == t) begin
      h = 1'b1;
      hl |= w[k].ldv;
    end
    if (h) x = {1'b1, hl};
    if (t == '0) x = {1'b1, LDVW'(0)};
    return x;
  endfunction

  // steering and resource checks
  localparam logic [2:0] Q_NONE = 3'd0, Q_I0 = 3'd1, Q_I1 = 3'd2, Q_M = 3'd3, Q_F = 3'd4;
  logic [1:0][2:0] q;
  logic [1:0] isld, isst, can, done0;
  logic rrdy1, rrdy2, lq1, lq2, sq1, sq2;
  logic i0f1, i0f2, i1f1, i1f2, mf1, mf2, ff1, ff2;
  logic [$clog2(IQ_INT_N+1)-1:0] occ0, occ1;
  rob_t [1:0] dp_rob;
  lqt_t [1:0] dp_lq;
  sqt_t [1:0] dp_sq;
  logic [1:0] dp_dep;
  logic       pref;  // which integer queue was emptier in the last cycle
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) pref <= 1'b0;
    else pref <= (occ0 > occ1);
  always_comb begin
    for (int s = 0; s < 2; s++) begin
      isld[s] = dc[s].ld;
      isst[s] = dc[s].st;
      done0[s] = dc[s].none;
      q[s] = dc[s].i0 ? Q_I0 : dc[s].i1 ? Q_I1 : dc[s].m ? Q_M : dc[s].f ? Q_F : Q_NONE;
    end
    // free choice: away from the partner's queue, else to the emptier one
    if (dc[0].any)
      q[0] = (ds_v[1] & dc[1].i0) ? Q_I1 : (ds_v[1] & dc[1].i1) ? Q_I0 : pref ? Q_I1 : Q_I0;
    if (dc[1].any)
      q[1] = (ds_v[0] & (q[0] == Q_I0)) ? Q_I1 : (ds_v[0] & (q[0] == Q_I1)) ? Q_I0 : pref ? Q_I1 : Q_I0;
    for (int s = 0; s < 2; s++) begin
      logic two;
      two = (s == 1) & ds_v[0];
      can[s] = two ? rrdy2 : rrdy1;
      case (q[s])
        Q_I0: can[s] = can[s] & ((two && q[0] == Q_I0) ? i0f2 : i0f1);
        Q_I1: can[s] = can[s] & ((two && q[0] == Q_I1) ? i1f2 : i1f1);
        Q_M: can[s] = can[s] & ((two && q[0] == Q_M) ? mf2 : mf1);
        Q_F: can[s] = can[s] & ((two && q[0] == Q_F) ? ff2 : ff1);
        default: ;
      endcase
      if (isld[s]) can[s] = can[s] & ((two && isld[0]) ? lq2 : lq1);
      if (isst[s]) can[s] = can[s] & ((two && isst[0]) ? sq2 : sq1);
    end
    dp_go[0] = ds_v[0] & can[0] & ~killing;
    dp_go[1] = ds_v[1] & can[1] & ~killing & (dp_go[0] | ~ds_v[0]);
  end

  // queue entries
  ptag_t [1:0] t1, t2, t3, td;
  intp_t [1:0] pi;
  memp_t [1:0] pm;
  fpp_t  [1:0] pf;
  logic [1:0][2:0] cl_i, cl_m, cl_f;
  logic [1:0] hd_i;
  ptag_t [1:0][1:0] ti;
  ptag_t [1:0][0:0] tm;
  ptag_t [1:0][2:0] tf;
  logic [1:0][1:0] ri;
  logic [1:0][0:0] rm;
  logic [1:0][2:0] rf, ff;  // ff, lff: for the FP queue
  logic [1:0][1:0][LDVW-1:0] li;
  logic [1:0][0:0][LDVW-1:0] lm;
  logic [1:0][2:0][LDVW-1:0] lf, lff;
  always_comb
    for (int s = 0; s < 2; s++) begin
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
        {rf[s][k], lf[s][k]} = tag_state(
          tf[s][k],
          r,
          l,
          wk,
          wkq,
          cancel,
          ent_hit(
            tf[s][k], g0, ep0, el0, 1'b1
          ) | ent_hit(
            tf[s][k], g1, ep1, el1, 1'b0)
        );
        {ff[s][k], lff[s][k]} = tag_state(tf[s][k], r, l, wk, wkq, cancel, '0);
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
          dep: dp_dep[s]
      };
      pf[s] = '{
          op: ds[s].d.op,
          fmt: ds[s].d.fmt,
          fmt2: ds[s].d.fmt2,
          rm: ds[s].d.rm,
          rd_fp: ds[s].d.rd_fp,
          pd: ds[s].pd,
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
  logic s0_v, s1_v, sf_v, s0_w, s1_w, sf_w_u, sm_ld;
  logic [NLP-1:0] sm_v, sm_w_u;
  logic [2:0] cls1_u;
  intp_t s0_p, s1_p;
  memp_t [NLP-1:0] sm_p;
  fpp_t            sf_p;
  rob_t s0_r, s1_r, sf_r;
  rob_t [NLP-1:0] sm_r;
  ptag_t [1:0] s0_t, s1_t;
  ptag_t [NLP-1:0][0:0] sm_t;
  ptag_t [2:0] sf_t;
  logic [LDVW-1:0] s0_l, s1_l, sf_l;
  logic [NLP-1:0][LDVW-1:0] sm_l;
  logic div_block, iq_stall, iq_ldblock;
  logic [7:0] fp_block;
  logic [1:0] en_i0, en_i1, en_m, en_f;
  always_comb
    for (int s = 0; s < 2; s++) begin
      en_i0[s] = dp_go[s] & (q[s] == Q_I0);
      en_i1[s] = dp_go[s] & (q[s] == Q_I1);
      en_m[s]  = dp_go[s] & (q[s] == Q_M);
      en_f[s]  = dp_go[s] & (q[s] == Q_F);
    end
  lv_iq #(
      .N(IQ_INT_N),
      .NSRC(2),
      .PW($bits(intp_t)),
      .CB(1'b0)
  ) u_iq0 (
      .clk,
      .rst_n,
      .kill,
      .free1(i0f1),
      .free2(i0f2),
      .occ(occ0),
      .enq_v(en_i0),
      .enq_pl(pi),
      .enq_rob(dp_rob),
      .enq_cls(cl_i),
      .enq_head(hd_i),
      .enq_tag(ti),
      .enq_rdy(ri),
      .enq_ldv(li),
      .wk,
      .cancel,
      .rob_head,
      .stall(1'b0),
      .cls_block(8'd0),
      .iss_v(s0_v),
      .iss_w(s0_w),
      .cls1_e(cls1_u[0]),
      .iss_pl(s0_p),
      .iss_rob(s0_r),
      .iss_tag(s0_t),
      .iss_ldv(s0_l),
      .ent_g(g0),
      .ent_pl(ep0),
      .ent_ldv(el0)
  );
  lv_iq #(
      .N(IQ_INT_N),
      .NSRC(2),
      .PW($bits(intp_t)),
      .C1(1'b1)
  ) u_iq1 (
      .clk,
      .rst_n,
      .kill,
      .free1(i1f1),
      .free2(i1f2),
      .occ(occ1),
      .enq_v(en_i1),
      .enq_pl(pi),
      .enq_rob(dp_rob),
      .enq_cls(cl_i),
      .enq_head(2'b00),
      .enq_tag(ti),
      .enq_rdy(ri),
      .enq_ldv(li),
      .wk,
      .cancel,
      .rob_head,
      .stall(1'b0),
      .cls_block({6'd0, div_block, 1'b0}),
      .iss_v(s1_v),
      .iss_w(s1_w),
      .cls1_e(cls1_u[1]),
      .iss_pl(s1_p),
      .iss_rob(s1_r),
      .iss_tag(s1_t),
      .iss_ldv(s1_l),
      .ent_g(g1),
      .ent_pl(ep1),
      .ent_ldv(el1)
  );
  logic [IQ_MEM_N-1:0] gm_u;
  memp_t [IQ_MEM_N-1:0] epm_u;
  logic [IQ_MEM_N-1:0][LDVW-1:0] elm_u;
  logic [IQ_FP_N-1:0] gf_u;
  fpp_t [IQ_FP_N-1:0] epf_u;
  logic [IQ_FP_N-1:0][LDVW-1:0] elf_u;
  logic [$clog2(IQ_MEM_N+1)-1:0] occm_u;
  logic [$clog2(IQ_FP_N+1)-1:0] occf_u;
  lv_iq #(
      .N(IQ_MEM_N),
      .NSRC(1),
      .PW($bits(memp_t)),
      .C1(1'b1),
      .NI(NLP)
  ) u_iqm (
      .clk,
      .rst_n,
      .kill,
      .free1(mf1),
      .free2(mf2),
      .occ(occm_u),
      .enq_v(en_m),
      .enq_pl(pm),
      .enq_rob(dp_rob),
      .enq_cls(cl_m),
      .enq_head(2'b00),
      .enq_tag(tm),
      .enq_rdy(rm),
      .enq_ldv(lm),
      .wk,
      .cancel,
      .rob_head,
      .stall(iq_stall),
      .cls_block({6'd0, iq_ldblock, 1'b0}),
      .iss_v(sm_v),
      .iss_w(sm_w_u),
      .cls1_e(sm_ld),
      .iss_pl(sm_p),
      .iss_rob(sm_r),
      .iss_tag(sm_t),
      .iss_ldv(sm_l),
      .ent_g(gm_u),
      .ent_pl(epm_u),
      .ent_ldv(elm_u)
  );
  // Integer operands of FP operations are rare: the FP queue hears of results of the
  // integer queues one cycle later and stays out of their select-to-wakeup path.
  wake_t [NWK-1:0] wkf;
  always_comb begin
    wkf = wk;
    for (int k = 0; k < 2; k++) begin
      wkf[k].tag             = wkq[k].tag;
      {wkf[k].v, wkf[k].ldv} = wk_age(wkq[k], cancel);
      wkf[k].v               = wkf[k].v & wkq[k].v;
    end
  end
  lv_iq #(
      .N(IQ_FP_N),
      .NSRC(3),
      .PW($bits(fpp_t))
  ) u_iqf (
      .clk,
      .rst_n,
      .kill,
      .free1(ff1),
      .free2(ff2),
      .occ(occf_u),
      .enq_v(en_f),
      .enq_pl(pf),
      .enq_rob(dp_rob),
      .enq_cls(cl_f),
      .enq_head(2'b00),
      .enq_tag(tf),
      .enq_rdy(ff),
      .enq_ldv(lff),
      .wk(wkf),
      .cancel,
      .rob_head,
      .stall(1'b0),
      .cls_block(fp_block),
      .iss_v(sf_v),
      .iss_w(sf_w_u),
      .cls1_e(cls1_u[2]),
      .iss_pl(sf_p),
      .iss_rob(sf_r),
      .iss_tag(sf_t),
      .iss_ldv(sf_l),
      .ent_g(gf_u),
      .ent_pl(epf_u),
      .ent_ldv(elf_u)
  );

  // single-cycle results are announced at selection
  assign wk[0] = '{
          v: s0_w & s0_p.rd_v & (s0_p.fu == FU_ALU | s0_p.fu == FU_BRU),
          tag: {1'b0, s0_p.pd},
          ldv: ldv_age(s0_l)
      };
  assign wk[1] = '{
          v: s1_w & s1_p.rd_v & (s1_p.fu == FU_ALU),
          tag: {1'b0, s1_p.pd},
          ldv: ldv_age(s1_l)
      };

  // ================================================================ RR stage
  logic r0_v, r1_v, rf_v;
  logic [NLP-1:0] rm_v;
  intp_t r0_p, r1_p;
  memp_t [NLP-1:0] rm_p;
  fpp_t            rf_p;
  rob_t r0_r, r1_r, rf_r;
  rob_t [NLP-1:0] rm_r;
  ptag_t [1:0] r0_t, r1_t;
  ptag_t [NLP-1:0] rm_t;
  ptag_t [    2:0] rf_t;
  logic [LDVW-1:0] r0_l, r1_l, rf_l;
  logic [NLP-1:0][LDVW-1:0] rm_l;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      r0_v <= 0;
      r1_v <= 0;
      rm_v <= '0;
      rf_v <= 0;
      r0_l <= '0;
      r1_l <= '0;
      rm_l <= '0;
      rf_l <= '0;
    end else begin
      r0_v <= s0_v;
      r1_v <= s1_v;
      rm_v <= sm_v;
      rf_v <= sf_v;
      r0_l <= ldv_age(s0_l);
      r1_l <= ldv_age(s1_l);
      rf_l <= ldv_age(sf_l);
      for (int p = 0; p < NLP; p++) rm_l[p] <= ldv_age(sm_l[p]);
    end
  always_ff @(posedge clk) begin
    r0_p <= s0_p;
    r0_r <= s0_r;
    r0_t <= s0_t;
    r1_p <= s1_p;
    r1_r <= s1_r;
    r1_t <= s1_t;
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

  ptag_t                std_tag;
  logic  [7:0][PRW-1:0] ira;
  logic  [7:0][   63:0] ird;
  logic  [3:0][PRW-1:0] fra;
  logic  [3:0][   63:0] frd;
  assign ira = {
    rm_t[1][PRW-1:0],
    rf_t[0][PRW-1:0],
    std_tag[PRW-1:0],
    rm_t[0][PRW-1:0],
    r1_t[1][PRW-1:0],
    r1_t[0][PRW-1:0],
    r0_t[1][PRW-1:0],
    r0_t[0][PRW-1:0]
  };
  assign fra = {std_tag[PRW-1:0], rf_t[2][PRW-1:0], rf_t[1][PRW-1:0], rf_t[0][PRW-1:0]};
  lv_rf #(
      .N (NPI),
      .NR(8),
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
      .NR(4),
      .NW(NWF),
      .Z (1'b0)
  ) u_frf (
      .clk,
      .ra(fra),
      .rd(frd),
      .w (wbf)
  );

  // bypass sources: results computed in this cycle and write-back registers
  wbus_t   [NWI-1:0] xi;  // ALU0, ALU1, load 0, long, load 1
  wbus_t   [NWF-1:0] xf;  // FPU, load 0, load 1

  // branch records, indexed by checkpoint
  brinfo_t           bitab                                   [0:NSNAP-1];
  always_ff @(posedge clk)
    for (int s = 0; s < 2; s++)
      if (dp_go[s] && ds[s].d.snap) bitab[ds[s].snap] <= ds[s].d.bi;

  // ================================================================ EX stage
  logic e0_v, e1_v;
  intp_t e0_p, e1_p;
  rob_t e0_r, e1_r;
  logic [LDVW-1:0] e0_l, e1_l;
  logic [63:0] e0_a, e0_b, e1_a, e1_b;
  aluc_t e0_c, e1_c;  // ALU controls
  brinfo_t                     e0_bi;
  logic    [NLP-1:0]           ag_v;
  memp_t   [NLP-1:0]           ag;
  rob_t    [NLP-1:0]           ag_r;
  logic    [NLP-1:0][LDVW-1:0] ag_l;
  logic    [NLP-1:0][    63:0] ag_base;
  function automatic logic [63:0] sx32(input logic [31:0] x);
    return {{32{x[31]}}, x};
  endfunction
  // operands
  logic r0_link;
  logic [63:0] b0_a, b0_b, b1_a, b1_b;
  logic  [NLP-1:0][63:0] bm;
  aluc_t                 r0_c;
  assign r0_link = (r0_p.op == ALU_LINK) & (r0_p.fu == FU_ALU);  // pc + 2 or 4
  always_comb begin
    r0_c = alu_dec(r0_link ? ALU_ADD : r0_p.op, r0_p.w);
    if (r0_p.fu == FU_BRU) begin
      r0_c = '0;
      r0_c.r_x = 1'b1;
    end  // the link address of a JALR
  end
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_b0a (
      .p  (r0_t[0][PRW-1:0]),
      .rfd(ird[0]),
      .ov (r0_p.use_pc & (r0_p.fu == FU_ALU)),
      .od ({{24{r0_p.pc[VAW-1]}}, r0_p.pc}),
      .x  (xi),
      .w  (wbi),
      .y  (b0_a)
  );
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_b0b (
      .p  (r0_t[1][PRW-1:0]),
      .rfd(ird[1]),
      .ov (r0_link | r0_p.use_imm),
      .od (r0_link ? (r0_p.rvc ? 64'd2 : 64'd4) : sx32(r0_p.imm)),
      .x  (xi),
      .w  (wbi),
      .y  (b0_b)
  );
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_b1a (
      .p  (r1_t[0][PRW-1:0]),
      .rfd(ird[2]),
      .ov (1'b0),
      .od ('0),
      .x  (xi),
      .w  (wbi),
      .y  (b1_a)
  );
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_b1b (
      .p  (r1_t[1][PRW-1:0]),
      .rfd(ird[3]),
      .ov (r1_p.use_imm),
      .od (sx32(r1_p.imm)),
      .x  (xi),
      .w  (wbi),
      .y  (b1_b)
  );
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_bm0 (
      .p  (rm_t[0][PRW-1:0]),
      .rfd(ird[4]),
      .ov (1'b0),
      .od ('0),
      .x  (xi),
      .w  (wbi),
      .y  (bm[0])
  );
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_bm1 (
      .p  (rm_t[1][PRW-1:0]),
      .rfd(ird[7]),
      .ov (1'b0),
      .od ('0),
      .x  (xi),
      .w  (wbi),
      .y  (bm[1])
  );
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      e0_v <= 0;
      e1_v <= 0;
      ag_v <= '0;
      e0_l <= '0;
      e1_l <= '0;
      ag_l <= '0;
    end else begin
      e0_v <= live(r0_v, kill, r0_r, cancel, r0_l);
      e1_v <= live(r1_v, kill, r1_r, cancel, r1_l);
      e0_l <= ldv_age(r0_l);
      e1_l <= ldv_age(r1_l);
      for (int p = 0; p < NLP; p++) begin
        ag_v[p] <= live(rm_v[p], kill, rm_r[p], cancel, rm_l[p]);
        ag_l[p] <= ldv_age(rm_l[p]);
      end
    end
  always_ff @(posedge clk) begin
    e0_p <= r0_p;
    e0_r <= r0_r;
    e1_p <= r1_p;
    e1_r <= r1_r;
    e0_c <= r0_c;
    e1_c <= alu_dec(r1_p.op, r1_p.w);
    e0_a <= b0_a;
    e0_b <= b0_b;
    e1_a <= b1_a;
    e1_b <= b1_b;
    e0_bi <= bitab[r0_p.snap];
    ag <= rm_p;
    ag_r <= rm_r;
    ag_base <= bm;
  end

  // ---- port 0: ALU, branches, CSR and system operations
  logic x0_ok;
  logic [63:0] alu0_y, alu1_y;
  assign x0_ok = live(e0_v, kill, e0_r, cancel, e0_l);
  lv_alu u_alu0 (
      .c(e0_c),
      .a(e0_a),
      .b(e0_b),
      .x({{24{blink[VAW-1]}}, blink}),
      .y(alu0_y)
  );
  logic misp, btaken;
  vpc_t btgt, blink, bbrpc;
  lv_bru u_bru (
      .op(e0_p.op),
      .a(e0_a),
      .b(e0_b),
      .imm(e0_p.imm),
      .pc(e0_p.pc),
      .rvc(e0_p.rvc),
      .bi(e0_bi),
      .misp,
      .taken(btaken),
      .target(btgt),
      .link(blink),
      .brpc(bbrpc)
  );
  assign xi[0].v    = e0_v & e0_p.rd_v & (e0_p.fu == FU_ALU | e0_p.fu == FU_BRU);
  assign xi[0].p    = e0_p.pd;
  assign xi[0].data = alu0_y;

  // branch result register
  rob_t      br_rob;
  redirect_t br_rd;
  bpupd_t    br_up;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      br_v <= 1'b0;
      br_misp <= 1'b0;
    end else begin
      br_v <= x0_ok & (e0_p.fu == FU_BRU);
      br_misp <= x0_ok & (e0_p.fu == FU_BRU) & misp;
    end
  always_ff @(posedge clk) begin
    br_rob <= e0_r;
    br_snap <= e0_p.snap;
    br_rd <= '0;
    br_rd.valid <= 1'b1;
    br_rd.pc <= btaken ? btgt : blink;
    br_rd.ghr_v <= 1'b1;
    br_rd.ghr_pre <= e0_bi.ghr;
    br_rd.ghr <= btaken ? hist_tk(e0_bi.ghr, bbrpc, btgt) : e0_bi.ghr;
    br_rd.same <= ~btaken & ~(&bbrpc[3:1]);  // go on in the same block
    br_rd.tix <= e0_bi.tix;
    br_rd.ras_v <= 1'b1;
    br_rd.ras_ptr   <= (e0_bi.ty == BT_CALL) ? e0_bi.ras_ptr + 1'b1 : (e0_bi.ty == BT_RET) ? e0_bi.ras_ptr - 1'b1 : e0_bi.ras_ptr;
    br_rd.ras_top_v <= (e0_bi.ty != BT_RET);
    br_rd.ras_top <= (e0_bi.ty == BT_CALL) ? blink : e0_bi.ras_top;
    br_up <= '0;
    br_up.valid <= x0_ok & (e0_p.fu == FU_BRU) & btaken & misp;
    br_up.pc <= bbrpc;
    br_up.target <= btgt;
    br_up.ty <= e0_bi.ty;
    br_up.way_v <= e0_bi.btb_hit;
    br_up.way <= e0_bi.btb_way;
    bp_trn.valid <= x0_ok & (e0_p.fu == FU_BRU) & ~e0_p.op[3];
    bp_trn.taken <= btaken;
    bp_trn.pc <= bbrpc;
    bp_trn.ghr <= e0_bi.ghr;
    bp_trn.ctr <= e0_bi.ctr;
    bp_trn.tix <= e0_bi.tix;
    bp_trn.th <= e0_bi.th;
    bp_trn.tc <= e0_bi.tc;
    bp_trn.tu <= e0_bi.tu;
  end
  always_comb begin
    be_rd = '0;
    if (rob_rd.valid) be_rd = rob_rd;
    else if (br_misp) be_rd = br_rd;
    bp_upd = br_up;
    if (!br_up.valid) begin
      if (rn_fire0) bp_upd = rn_up[0];
      else if (rn_fire1) bp_upd = rn_up[1];
    end
  end

  // ---- CSR instructions (oldest instruction only)
  logic csr_go, csr_ill, cq_v, cq_rdv;
  logic [63:0] csr_rd, cq_d;
  logic    [PRW-1:0] cq_p;
  rob_t              cq_r;
  excrep_t           ex_csr;
  logic              cq_take;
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
  logic [31:0] e0_csrinst;
  logic [ 4:0] e0_csrrd;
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

  // ---- port 1: ALU, multiply and bit count, divide
  logic x1_ok, m2_v, m3_v, m2_rdv, m3_rdv, e1_mul;
  logic [PRW-1:0] m2_p, m3_p;
  rob_t m2_r, m3_r;
  logic [63:0] mul_y;
  assign x1_ok  = live(e1_v, kill, e1_r, cancel, e1_l);
  assign e1_mul = e1_v & (e1_p.fu == FU_MUL);
  lv_alu u_alu1 (
      .c(e1_c),
      .a(e1_a),
      .b(e1_b),
      .x('0),
      .y(alu1_y)
  );
  assign xi[1].v    = e1_v & e1_p.rd_v & (e1_p.fu == FU_ALU);
  assign xi[1].p    = e1_p.pd;
  assign xi[1].data = alu1_y;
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
      div_block <= dv_busy | (s1_v & (s1_p.fu == FU_DIV)) | (r1_v & (r1_p.fu == FU_DIV)) | (e1_v & (e1_p.fu == FU_DIV));
  lv_div u_div (
      .clk,
      .rst_n,
      .start(x1_ok & (e1_p.fu == FU_DIV)),
      .op(e1_p.op[2:0]),
      .w(e1_p.w),
      .a(e1_a),
      .b(e1_b),
      .kill(dv_kill),
      .busy(dv_busy),
      .done(dv_done),
      .take(dv_take),
      .y(dv_y)
  );
  always_ff @(posedge clk)
    if (x1_ok && e1_p.fu == FU_DIV) begin
      dv_p   <= e1_p.pd;
      dv_r   <= e1_r;
      dv_rdv <= e1_p.rd_v;
    end

  // ================================================================= FP pipe
  typedef struct packed {
    logic            v;
    rob_t            rob;
    logic [PRW-1:0]  p;
    logic            isint, isdiv;
    logic [LDVW-1:0] ldv;
  } fsr_t;
  fsr_t [FP_LAT_MAX+2:0] fsr, fsr_n;
  logic            fx_v;
  fpp_t            fx_p;
  rob_t            fx_r;
  logic [LDVW-1:0] fx_l;
  logic [63:0] fx_a, fx_b, fx_c, fx_i;
  logic [63:0] bf_a, bf_b, bf_c, bf_i;
  lv_byp #(
      .NX(NWF),
      .NW(NWF)
  ) u_bfa (
      .p  (rf_t[0][PRW-1:0]),
      .rfd(frd[0]),
      .ov (1'b0),
      .od ('0),
      .x  (xf),
      .w  (wbf),
      .y  (bf_a)
  );
  lv_byp #(
      .NX(NWF),
      .NW(NWF)
  ) u_bfb (
      .p  (rf_t[1][PRW-1:0]),
      .rfd(frd[1]),
      .ov (1'b0),
      .od ('0),
      .x  (xf),
      .w  (wbf),
      .y  (bf_b)
  );
  lv_byp #(
      .NX(NWF),
      .NW(NWF)
  ) u_bfc (
      .p  (rf_t[2][PRW-1:0]),
      .rfd(frd[2]),
      .ov (1'b0),
      .od ('0),
      .x  (xf),
      .w  (wbf),
      .y  (bf_c)
  );
  lv_byp #(
      .NX(NWI),
      .NW(NWI)
  ) u_bfi (
      .p  (rf_t[0][PRW-1:0]),
      .rfd(ird[6]),
      .ov (1'b0),
      .od ('0),
      .x  (xi),
      .w  (wbi),
      .y  (bf_i)
  );
  logic fd_act, fd_sch, fd_ins, fd_int_u;
  rob_t           fd_r;
  logic [PRW-1:0] fd_p;
  logic           fcred;
  lv_fpu_if fpif ();
  lv_fpu u_fpu (
      .clk,
      .rst_n,
      .fp(fpif)
  );

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      fx_v <= 1'b0;
      fx_l <= '0;
    end else begin
      fx_v <= live(rf_v, kill, rf_r, cancel, rf_l);
      fx_l <= ldv_age(rf_l);
    end
  always_ff @(posedge clk) begin
    fx_p <= rf_p;
    fx_r <= rf_r;
    fx_a <= bf_a;
    fx_b <= bf_b;
    fx_c <= bf_c;
    fx_i <= bf_i;
  end
  logic fx_ok, fx_isdiv, rf_isdiv;
  always_ff @(posedge clk) begin
    rf_isdiv <= (fp_class(sf_p.op) == FPC_DIV);
    fx_isdiv <= rf_isdiv;
  end
  assign fx_ok         = live(fx_v, kill, fx_r, cancel, fx_l);
  assign fpif.req      = fx_isdiv ? fx_ok : fx_v;
  assign fpif.op       = fx_p.op;
  assign fpif.fmt      = fx_p.fmt;
  assign fpif.rm       = fx_p.rm;
  assign fpif.a        = fx_a;
  assign fpif.b        = fx_b;
  assign fpif.c        = fx_c;
  assign fpif.ia       = fx_i;
  assign fpif.div_kill = fd_act & is_killed(kill, fd_r);
  assign fpif.div_take = fsr[0].v & fsr[0].isdiv;

  // result bus reservation: slot k holds the operation whose result appears
  // k cycles from now
  logic fd_done;  // the divider holds its result until it is taken
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) fd_done <= 1'b0;
    else fd_done <= fd_act & fpif.div_done;
  assign fd_ins = fd_act & fd_done & ~fd_sch & ~fsr[3].v & ~is_killed(kill, fd_r);
  logic ncred;  // credit for the next cycle; pops count one cycle later
  always_comb begin
    logic [2:0] nint;
    fsr_n = '0;
    for (int k = 0; k < FP_LAT_MAX + 2; k++) begin
      fsr_n[k]     = fsr[k+1];
      fsr_n[k].v   = live(fsr[k+1].v, kill, fsr[k+1].rob, cancel, fsr[k+1].ldv);
      fsr_n[k].ldv = ldv_age(fsr[k+1].ldv);
    end
    for (int k = 2; k <= FP_LAT_MAX; k++)
    if (sf_p.lat[k])  // fp_block keeps this slot free
      fsr_n[k] = '{
          v: sf_v,
          rob: sf_r,
          p: sf_p.pd,
          isint: ~sf_p.rd_fp,
          isdiv: 1'b0,
          ldv: ldv_age(sf_l)
      };
    if (fd_ins) fsr_n[2] = '{v: 1'b1, rob: fd_r, p: fd_p, isint: 1'b0, isdiv: 1'b1, ldv: '0};
    // integer results go through a small FIFO: limit the number in flight
    nint = f2i_cnt;
    for (int k = 0; k <= FP_LAT_MAX + 2; k++) nint = nint + 3'(fsr[k].v & fsr[k].isint);
    ncred = (sf_v & ~sf_p.rd_fp) ? (nint < 3'd3) : (nint < 3'd4);
    for (int c = 0; c < 8; c++) begin
      logic [3:0] l;
      l = fp_latency(2'(c >> 1), 1'(c));
      if (fpcls_e'(2'(c >> 1)) == FPC_DIV)
        fp_block[c] = fd_act | (rf_v & rf_isdiv) | (fx_v & fx_isdiv);
      else
        fp_block[c] = fsr[l + 4'd1].v | (fd_act & fd_done & ~fd_sch & (l == 4'd2)) | (~fcred & (fpcls_e'(2'(c >> 1)) != FPC_FMA));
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
      if (fx_ok & fx_isdiv) begin
        fd_act <= 1'b1;
        fd_sch <= 1'b0;
      end else if (fpif.div_take | fpif.div_kill) fd_act <= 1'b0;
      else if (fd_ins) fd_sch <= 1'b1;
    end
  always_ff @(posedge clk)
    if (fx_ok & fx_isdiv) begin
      fd_r <= fx_r;
      fd_p <= fx_p.pd;
    end
  // wakeups ignore kills everywhere: all consumers are younger and die as well
  assign wk[4] = '{
          v: fsr[2].v & ~ldv_hit(fsr[2].ldv, cancel) & ~fsr[2].isint,
          tag: {1'b1, fsr[2].p},
          ldv: ldv_age(fsr[2].ldv)
      };

  logic [63:0] fres;
  logic [ 4:0] ffl;
  logic        f0_ok;
  assign fres  = fsr[0].isdiv ? fpif.div_data : fpif.rsp_data;
  assign ffl   = fsr[0].isdiv ? fpif.div_flags : fpif.rsp_flags;
  assign f0_ok = fsr[0].v & ~is_killed(kill, fsr[0].rob);
  assign xf[0] = '{v: fsr[0].v & ~fsr[0].isint, p: fsr[0].p, data: fres};
  logic wbf_cp, wbf_ff;
  rob_t       wbf_r;
  logic [4:0] wbf_fl;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wbf_cp <= 1'b0;
      wbf_ff <= 1'b0;
    end else begin
      wbf_cp <= f0_ok & ~fsr[0].isint;
      wbf_ff <= f0_ok;
    end
  always_ff @(posedge clk) begin
    wbf_r  <= fsr[0].rob;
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
  logic [1:0] f2i_h, f2i_t2;
  logic [2:0] f2i_cnt;
  logic f2i_pop, f2i_take;
  assign f2i_pop = (f2i_cnt != 0) & (~f2i[f2i_h].v | f2i_take);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      f2i <= '0;
      f2i_h <= '0;
      f2i_t2 <= '0;
      f2i_cnt <= '0;
    end else begin
      for (int i = 0; i < 4; i++) if (is_killed(kill, f2i[i].rob)) f2i[i].v <= 1'b0;
      if (fsr[0].v & fsr[0].isint) begin
        f2i[f2i_t2] <= '{
            v: f0_ok,
            rdv: (fsr[0].p != '0),
            rob: fsr[0].rob,
            p: fsr[0].p,
            d: fres
        };
        f2i_t2 <= f2i_t2 + 1'b1;
      end
      if (f2i_pop) begin
        f2i_h <= f2i_h + 1'b1;
        f2i[f2i_h].v <= 1'b0;
      end
      f2i_cnt <= f2i_cnt + 3'(fsr[0].v & fsr[0].isint) - 3'(f2i_pop);
    end

  // ================================================= long-latency result port
  logic lg_ok;
  assign lg_ok    = ~m3_v & ~e1_mul;
  // a result killed in this cycle still takes the port, but is not written
  assign f2i_take = lg_ok & (f2i_cnt != 0) & f2i[f2i_h].v;
  assign cq_take  = lg_ok & ~f2i_take & cq_v;
  assign dv_take  = lg_ok & ~f2i_take & ~cq_v & dv_done;
  rob_t lg_r, wbl_r;
  logic lg_v, wbl_cp;
  always_comb begin
    xi[3] = '0;
    lg_v  = 1'b0;
    lg_r  = m3_r;
    if (m3_v) begin
      lg_v  = 1'b1;
      xi[3] = '{v: m3_rdv, p: m3_p, data: mul_y};
    end else if (f2i_take) begin
      lg_v  = 1'b1;
      xi[3] = '{v: f2i[f2i_h].rdv, p: f2i[f2i_h].p, data: f2i[f2i_h].d};
      lg_r  = f2i[f2i_h].rob;
    end else if (cq_take) begin
      lg_v  = 1'b1;
      xi[3] = '{v: cq_rdv, p: cq_p, data: cq_d};
      lg_r  = cq_r;
    end else if (dv_take) begin
      lg_v  = 1'b1;
      xi[3] = '{v: dv_rdv, p: dv_p, data: dv_y};
      lg_r  = dv_r;
    end
    if (is_killed(kill, lg_r)) lg_v = 1'b0;
    if (e1_mul) wk[3] = '{v: ~ldv_hit(e1_l, cancel) & e1_p.rd_v, tag: {1'b0, e1_p.pd}, ldv: '0};
    else wk[3] = '{v: ~m3_v & xi[3].v, tag: {1'b0, xi[3].p}, ldv: '0};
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
  logic x0_cp, x1_cp;
  rob_t x0_r, x1_r;
  logic [NLP-1:0] r3_v, r3_ok, r3_fp;
  logic [NLP-1:0][PRW-1:0] r3_p;
  logic [NLP-1:0][63:0] r3_data;
  assign xi[2] = '{v: r3_v[0] & ~r3_fp[0], p: r3_p[0], data: r3_data[0]};
  assign xi[4] = '{v: r3_v[1] & ~r3_fp[1], p: r3_p[1], data: r3_data[1]};
  assign xf[1] = '{v: r3_v[0] & r3_fp[0], p: r3_p[0], data: r3_data[0]};
  assign xf[2] = '{v: r3_v[1] & r3_fp[1], p: r3_p[1], data: r3_data[1]};
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      wbi_v  <= '0;
      wbf_v  <= '0;
      x0_cp  <= 1'b0;
      x1_cp  <= 1'b0;
      wbl_cp <= 1'b0;
    end else begin
      wbi_v <= {
        xi[4].v & r3_ok[1], xi[3].v & lg_v, xi[2].v & r3_ok[0], xi[1].v & x1_ok, xi[0].v & x0_ok
      };
      wbf_v <= {xf[2].v & r3_ok[1], xf[1].v & r3_ok[0], f0_ok & ~fsr[0].isint};
      x0_cp <= x0_ok & (e0_p.fu == FU_ALU | e0_p.fu == FU_BRU);
      x1_cp <= x1_ok & (e1_p.fu == FU_ALU);
      wbl_cp <= lg_v;
    end
  always_ff @(posedge clk) begin
    wbi_d <= xi;
    wbf_d <= xf;
    x0_r  <= e0_r;
    x1_r  <= e1_r;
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
  logic d_arv, d_arr, d_rv, d_awv, d_awr, d_awid, d_wv, d_wr, d_wl, d_bv, d_bid, ev_dc, ev_walk;
  logic [PAW-1:0] d_ara, d_awa;
  logic [1:0] d_arid, d_rid;
  logic [127:0] d_wd;
  logic uc_req, uc_we, uc_ack, uc_rsp, uc_err;
  logic [PAW-1:0] uc_addr;
  logic [1:0] uc_size;
  logic [63:0] uc_wdata, uc_rdata;
  logic [7:0] uc_wstrb;
  fu_e [1:0] lfu;
  logic [1:0][5:0] lop;
  logic [1:0] lw, lrdv, lrdfp, ldwr;
  logic [1:0][PRW-1:0] lpd;
  logic [1:0][8:0] lhash;
  ptag_t [NWR-1:0] wrt;
  logic [NWR-1:0] wrv;
  always_comb begin
    for (int s = 0; s < 2; s++) begin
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
  assign wk[2] = lwk[0];
  assign wk[5] = lwk[1];

  lv_lsu u_lsu (
      .clk,
      .rst_n,
      .dram_end,
      .kill,
      .dvm,
      .pmp,
      .lq_rdy1(lq1),
      .lq_rdy2(lq2),
      .sq_rdy1(sq1),
      .sq_rdy2(sq2),
      .dp_lq,
      .dp_sq,
      .dp_dep,
      .dp_lqv(dp_go & isld),
      .dp_sqv(dp_go & isst),
      .dp_ld0(ds_v[0] & isld[0]),
      .dp_st0(ds_v[0] & isst[0]),
      .dp_rob,
      .dp_fu(lfu),
      .dp_op(lop),
      .dp_w(lw),
      .dp_rdv(lrdv),
      .dp_rdfp(lrdfp),
      .dp_pd(lpd),
      .dp_dtag(td),
      .dp_dwr(ldwr),
      .dp_hash(lhash),
      .iq_stall,
      .iq_ldblock,
      .iq_ld(sm_ld),
      .ag_v,
      .ag,
      .ag_rob(ag_r),
      .ag_base,
      .ag_ldv(ag_l),
      .std_tag,
      .std_data(std_tag[PRW] ? frd[3] : ird[5]),
      .wr_tag(wrt),
      .wr_v(wrv),
      .wk(lwk),
      .cancel,
      .r3_v,
      .r3_ok,
      .r3_fp,
      .r3_p,
      .r3_data,
      .cp_ld_v,
      .cp_ld_rob(cp_ld_r),
      .cp_st_v,
      .cp_st_rob(cp_st_r),
      .ex(ex_ls),
      .rp_v,
      .rp_rob(rp_r),
      .rob_head,
      .rob_head_v,
      .c_ld,
      .c_st,
      .drain_req(sst == SY_DRAIN),
      .drained,
      .clean_req,
      .clean_done,
      .tlb_flush,
      .mm_req(dm_req),
      .mm_vpn(dm_vpn),
      .mm_st(dm_st),
      .mm_ack(dm_ack),
      .mm_done(dm_done),
      .mm_flt,
      .mm_cause,
      .mm_fill(dm_fill),
      .mm_ent,
      .pt_req,
      .pt_pa,
      .pt_rsp,
      .pt_data,
      .pt_err,
      .ar_valid(d_arv),
      .ar_ready(d_arr),
      .ar_addr(d_ara),
      .ar_id(d_arid),
      .r_valid(d_rv),
      .r_id(d_rid),
      .r_data,
      .r_err,
      .r_last,
      .aw_valid(d_awv),
      .aw_ready(d_awr),
      .aw_addr(d_awa),
      .aw_id(d_awid),
      .w_valid(d_wv),
      .w_ready(d_wr),
      .w_data(d_wd),
      .w_last(d_wl),
      .b_valid(d_bv),
      .b_id(d_bid),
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
      .ev_dcmiss(ev_dc),
      .tr_st_v(trace_st_v),
      .tr_st_pa(trace_st_pa),
      .tr_st_mask(trace_st_mask),
      .tr_st_data(trace_st_data),
      .dc_tag_req(sram_dc_tag_req),
      .dc_tag_rd(sram_dc_tag_rd),
      .dc_dat_req(sram_dc_dat_req),
      .dc_dat_rd(sram_dc_dat_rd)
  );

  lv_mmu u_mmu (
      .clk,
      .rst_n,
      .dram_end,
      .flush(tlb_flush),
      .ivm,
      .dvm,
      .i_req(im_req),
      .i_vpn(im_vpn),
      .i_ack(im_ack),
      .i_done(im_done),
      .d_req(dm_req),
      .d_vpn(dm_vpn),
      .d_st(dm_st),
      .d_ack(dm_ack),
      .d_done(dm_done),
      .flt(mm_flt),
      .cause(mm_cause),
      .i_fill(im_fill),
      .d_fill(dm_fill),
      .ent(mm_ent),
      .pt_req,
      .pt_pa,
      .pt_rsp,
      .pt_data,
      .pt_err,
      .ev_walk,
      .stlb_req(sram_stlb_req),
      .stlb_rd(sram_stlb_rd)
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
  logic ev_v, ev_trap, ev_int, ev_xret, ev_xret_m, ev_take, c_ffv, c_fpdirty, tr_int, pe_replay;
  logic [4:0] ev_cause, c_fflags, tr_cause;
  logic [63:0] ev_tval;
  vpc_t ev_pc, ev_tgt;
  lv_rob u_rob (
      .clk,
      .rst_n,
      .boot_pc,
      .rdy1(rrdy1),
      .rdy2(rrdy2),
      .dp_rob,
      .dp_v(dp_go),
      .dp_p0(ds_v[0]),
      .dp(ds),
      .dp_done(done0),
      .cp_v({cp_ld_v[1], sst == SY_DONE, cp_st_v, wbf_cp, wbl_cp, cp_ld_v[0], x1_cp, x0_cp}),
      .cp_rob({cp_ld_r[1], srob, cp_st_r, wbf_r, wbl_r, cp_ld_r[0], x1_r, x0_r}),
      .ff_v(wbf_ff),
      .ff_rob(wbf_r),
      .ff_flags(wbf_fl),
      .rp_v,
      .rp_rob(rp_r),
      .ex_ls,
      .ex_csr,
      .br_kill(br_misp),
      .br_rob,
      .kill,
      .head(rob_head),
      .head_v(rob_head_v),
      .head_rd(rob_head_rd),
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
      .rd(rob_rd),
      .pe_replay,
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
      .ex_v(csr_go),
      .ex_f3(e0_p.op[2:0]),
      .ex_addr(e0_p.imm[11:0]),
      .ex_nowr(e0_p.op[1] & (e0_p.imm[16:12] == 5'd0)),
      .ex_wd(e0_p.op[2] ? {59'd0, e0_p.imm[16:12]} : e0_a),
      .ex_rd(csr_rd),
      .ex_ill(csr_ill),
      .c_v,
      .c_fflags,
      .c_fpdirty,
      .ev_trap,
      .ev_int,
      .ev_xret,
      .ev_xret_m,
      .ev_cause,
      .ev_tval,
      .ev_pc,
      .ev_take,
      .ev_tgt,
      .tr_int,
      .tr_cause,
      .prv,
      .ivm,
      .dvm,
      .fs_off,
      .frm,
      .tvm,
      .tw,
      .tsr,
      .pmp,
      .pmp_upd,
      .int_pend,
      .wfi_wake
  );

  // ==================================================================== trace
  assign trace_trap  = ev_trap | tr_int;
  assign trace_int   = tr_int;
  assign trace_cause = tr_cause;
  assign trace_epc   = {{24{ev_pc[VAW-1]}}, ev_pc};
`ifndef SYNTHESIS
  // the early match at dispatch must equal a comparison with the wakeup nets
  function automatic logic [LDVW:0] wk_hit(input ptag_t t, input wake_t [1:0] w);
    wk_hit = '0;
    for (int k = 0; k < 2; k++) if (w[k].v && w[k].tag == t) wk_hit |= {1'b1, w[k].ldv};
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
  for (genvar s = 0; s < 2; s++) begin : g_tgt
    vpc_t im;
    assign im = {{8{rn_d[s].imm[31]}}, rn_d[s].imm};
    a_tgt :
    assert property (@(posedge clk) disable iff (!rst_n) rn_v[s] |-> sum_is(
        rn_d[s].pc, im, rn_d[s].bi.target
    ) == (rn_d[s].pc + im == rn_d[s].bi.target))
    else $error("branch target check differs");
  end
  for (genvar s = 0; s < 2; s++) begin : g_early_s
    for (genvar k = 0; k < 3; k++) begin : g_early_k
      a_early :
      assert property (@(posedge clk) ds_v[s] |-> (ent_hit(
          tf[s][k], g0, ep0, el0, 1'b1
      ) | ent_hit(
          tf[s][k], g1, ep1, el1, 1'b0
      )) == wk_hit(
          tf[s][k], wk[1:0]
      ))
      else $error("early wakeup match differs");
    end
  end
  assign trace_wd[0] = trace[0].rd_fp ? u_frf.mem[trace[0].pd[FPW-1:0]] : u_irf.mem[trace[0].pd[IPW-1:0]];
  assign trace_wd[1] = trace[1].rd_fp ? u_frf.mem[trace[1].pd[FPW-1:0]] : u_irf.mem[trace[1].pd[IPW-1:0]];
`else
  assign trace_wd = '0;
`endif
  assign perf = {
    ag_v[1],
    (|(ds_v & ~dp_go)),
    (rn_v != 0 && !(|rn_take)),
    (d_v == 0),
    |cancel,
    pe_replay,
    dc_rd.valid,
    br_misp,
    br_v,
    ev_walk,
    ev_dc,
    ev_ic
  };
  wire unused = &{1'b0, c_ffv, ev_v, occm_u, occf_u, fd_int_u, e0_p.pc};
  assign fd_int_u = 1'b0;
endmodule
