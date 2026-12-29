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
// lv_csr : CSR file, trap entry/return and interrupt selection
//
//   * CSRs of M, S and U mode, among them the FP state, the cycle, time and instruction counters,
//     the timer compare register of S mode (Sstc) and the memory protection with PMP_N entries,
//     delivered decoded to lv_pmp
//   * Performance monitoring: HPM_N counters, each for one of the events that lv_core collects
//     (Zihpm), with overflow interrupt (Sscofpmf), and filters by mode for them and for cycle and
//     instret (Smcntrpmf)
//   * Pointer masking (Smmpm, Smnpm, Ssnpm): the fields PMM of mseccfg, menvcfg and senvcfg, and the
//     choice of the one for data accesses
//   * A CSR instruction is executed when it is the oldest one (ex_*).  ex_ill: the CSR does not
//     exist or may not be accessed in this mode
//   * Traps and returns come from lv_rob (ev_*), one cycle after they have reached the head of the
//     reorder buffer.  This module changes the state in that cycle and gives the address to go on
//     with (ev_tgt)
//   * Interrupts: the inputs go through two flip-flops, the enabled one with the highest priority
//     is selected, and int_pend asks the front end for a place in the instruction stream to take it
//   * Debug mode: entered by ebreak, by a request to halt or after a single step.  dbg_rv starts
//     the front end at dbg_rpc, to go on with the program or to run one of the debug module.  The
//     CSRs DDATA and DTMP exist only there (see lv_dbg)
//
// The mode, the translation contexts of fetches (ivm) and data accesses (dvm), rounding mode and
// the permissions for cache-block operations are outputs for the other units.
// ============================================================================
module lv_csr
  import lv_pkg::*;
(
    input  logic                 clk,
    input  logic                 rst_n,
    // platform
    input  logic     [     63:0] mtime,
    input  logic                 irq_msip,
    irq_mtip,
    irq_meip,
    irq_seip,
    // CSR instruction, executed when it is the oldest instruction
    input  logic                 ex_v,
    input  logic     [      2:0] ex_f3,
    input  logic     [     11:0] ex_addr,
    input  logic                 ex_nowr,    // csrrs/csrrc with x0 / zimm 0
    input  logic     [     63:0] ex_wd,
    output logic     [     63:0] ex_rd,
    output logic                 ex_ill,
    // commit
    input  logic     [   DW-1:0] c_v,
    input  logic     [      4:0] c_fflags,
    input  logic                 c_fpdirty,
    // events for the counters mhpmcounter3 and up, as many of each as happen in a cycle
    input  evt_t                 hpm_ev,
    // events
    input  logic                 ev_trap,
    ev_int,
    ev_xret,
    ev_xret_m,
    input  logic     [      4:0] ev_cause,
    input  logic     [     63:0] ev_tval,
    input  vpc_t                 ev_pc,
    input  logic                 ev_brk,     // the trap is an ebreak
    input  logic                 ev_stp,     // the single step is finished
    output logic                 ev_take,
    output logic                 ev_park,    // debug mode: entered, or the program has ended
    output vpc_t                 ev_tgt,
    output logic                 tr_v,       // a trap is taken
    output logic                 tr_int,     // trace: an interrupt trap is taken
    output logic     [      4:0] tr_cause,
    // machine state
    output logic     [      1:0] prv,
    output vmctx_t               ivm,        // fetch translation context
    output vmctx_t               dvm,        // data translation context
    output logic                 fs_off,
    output logic     [      2:0] frm,
    output cbe_t                 cbe,
    output logic                 tvm,
    tw,
    tsr,
    output logic                 pbmte,      // page table entries choose the memory type
    output pmpe_t    [PMP_N-1:0] pmp,        // physical memory protection
    output logic                 pmp_upd,    // ... was written: translations are void
    output logic                 int_pend,
    output logic                 wfi_wake,
    // debugging
    input  dbg_req_t             dbg_req,
    output dbg_rsp_t             dbg_rsp,
    output logic                 dbg,        // debug mode
    output logic                 step,       // execute one instruction
    output logic                 dbg_rv,     // start at dbg_rpc: resume, or run a program
    output vpc_t                 dbg_rpc
);
  // --------------------------------------------------------------- registers
  logic s_mie, s_sie, s_mpie, s_spie, s_spp, s_mprv, s_sum, s_mxr, s_tvm, s_tw, s_tsr;
  logic [1:0] s_mpp, s_fs;
  logic [15:0] medeleg;
  logic [13:0] mideleg, mie;
  logic r_ssip, r_stip, r_seip, r_lcofip;
  logic [63:0] mtvec, stvec, mscratch, sscratch, mepc, sepc, mcause, scause, mtval, stval;
  logic [31:0] mcounteren, scounteren;
  logic me_fiom, se_fiom, me_stce, me_cbcf, se_cbcf, me_cbze, se_cbze, me_pbmt;
  logic [1:0] me_cbie, se_cbie;
  logic [1:0] ms_pmm, me_pmm, se_pmm;  // pointer masking in M, S and U mode
  logic [63:0] satp, stimecmp, mcycle, minstret;
  logic [4:0] fflags;
  logic [2:0] r_frm;
  logic irskip;
  logic ih_cy, ih_ir;  // mcountinhibit
  logic [$clog2(
DW+1
)-1:0] ic_q;  // instructions committed in the last cycle, minstret has them one cycle later
  logic [63:0] mtime_q;
  // debug mode
  logic d_ebm, d_ebs, d_ebu, d_stepie, d_mprv, d_step, ebk_q, halt_q;
  logic [2:0] d_cause;
  logic [1:0] d_prv;
  vpc_t       dpc;
  logic [63:0] dscr0, dscr1, dtmp;
  logic stip_q, msip_q, mtip_q, meip_q, seip_q;
  logic [3:0] irq_s;  // first stage of the synchronizers: the interrupts may come from any clock domain

  logic [13:0] mip;
  assign mip = {
    r_lcofip,
    1'b0,
    meip_q,
    1'b0,
    r_seip | seip_q,
    1'b0,
    mtip_q,
    1'b0,
    me_stce ? stip_q : r_stip,
    1'b0,
    msip_q,
    1'b0,
    r_ssip,
    1'b0
  };

  logic [63:0] mstatus;
  localparam logic [63:0] SST_MASK = 64'h8000_0003_000D_E762;
  // Floating-point status of the committed instructions: one register behind the commit, forwarded to
  // the reads.  CSR instructions execute as the oldest instruction, so nothing commits in that cycle.
  logic [4:0] ff_q, fflags_e;
  logic       fd_q;
  logic [1:0] fs_e;
  assign fflags_e = fflags | ff_q;
  assign fs_e     = fd_q ? 2'd3 : s_fs;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ff_q <= '0;
      fd_q <= 1'b0;
    end else begin
      ff_q <= c_fflags;
      fd_q <= c_fpdirty;
    end
  assign mstatus = {
    (fs_e == 2'd3),
    27'd0,
    4'b1010,
    9'd0,
    s_tsr,
    s_tw,
    s_tvm,
    s_mxr,
    s_sum,
    s_mprv,
    2'b00,
    fs_e,
    s_mpp,
    2'b00,
    s_spp,
    s_mpie,
    1'b0,
    s_spie,
    1'b0,
    s_mie,
    1'b0,
    s_sie,
    1'b0
  };

  assign fs_off = (s_fs == 2'd0);
  assign frm = r_frm;
  assign tvm = s_tvm;
  assign pbmte = me_pbmt;
  // Registered: a change of the mode or of these registers flushes the pipeline, so no instruction sees the old value.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) cbe <= '0;
    else begin
      cbe.cf <= (prv == PRV_M) | (me_cbcf & ((prv == PRV_S) | se_cbcf));
      cbe.iv <= (prv == PRV_M) | ((|me_cbie) & ((prv == PRV_S) | (|se_cbie)));
      cbe.fl <= (prv != PRV_M) & ((me_cbie == 2'd1) | ((prv == PRV_U) & (se_cbie == 2'd1)));
      cbe.ze <= (prv == PRV_M) | (me_cbze & ((prv == PRV_S) | se_cbze));
    end
  assign tw = s_tw;
  assign tsr = s_tsr;
  assign wfi_wake = (|(mip & mie)) | halt_q | d_step | dbg;

  always_comb begin
    ivm.prv  = prv;
    ivm.sum  = 1'b0;
    ivm.mxr  = 1'b0;
    ivm.vm   = satp[63];
    ivm.asid = satp[59:44];
    ivm.ppn  = satp[43:0];
    ivm.pm   = '0;  // fetches are never masked
    dvm      = ivm;
    dvm.prv  = (s_mprv & (~dbg | d_mprv)) ? s_mpp : prv;
    dvm.sum  = s_sum;
    dvm.mxr  = s_mxr;
    dvm.vm   = satp[63] & (dvm.prv != PRV_M);
    // Pointer masking: the setting of the effective mode.  While MXR is set there is none below M mode, translated or not.
    dvm.pm   = (dvm.prv == PRV_M) ? ms_pmm : s_mxr ? 2'd0 : (dvm.prv == PRV_S) ? me_pmm : se_pmm;
    ivm.vm   = satp[63] & (prv != PRV_M);
  end

  // ------------------------------------------------ physical memory protection
  // All 64 entries exist, those from PMP_N on are zero.  Regions are multiples of 4 KiB: of pmpaddr the bits above 9 are
  // compared; bit 9 is kept because it tells the size of a NAPOT region.
  localparam int unsigned PMAW = PAW - 11;  // bits kept of a pmpaddr, from bit 9 on
  logic [PMP_N-1:0] pm_l, pm_x, pm_w, pm_r;
  logic [PMP_N-1:0][     1:0] pm_a;  // 0 off, 1 TOR, 3 NAPOT
  logic [PMP_N-1:0][PMAW-1:0] pm_ad;
  logic [PMP_N-1:0][PAW-1:12] pm_mk;
  logic [PMP_N-1:0] pm_cs, pm_as;  // configuration, address selected
  logic is_pmcfg, is_pmadr;
  logic [63:0] pm_rd;
  always_comb begin
    logic [5:0] ai;
    is_pmcfg = (ex_addr[11:4] == 8'h3A) & ~ex_addr[0];  // pmpcfg0, 2, ... 14
    is_pmadr = (ex_addr[11:4] >= 8'h3B) & (ex_addr[11:4] <= 8'h3E);
    ai       = {ex_addr[5:4] + 2'd1, ex_addr[3:0]};
    pm_rd    = '0;
    for (int i = 0; i < PMP_N; i++) begin
      pm_cs[i] = is_pmcfg & (ex_addr[3:1] == 3'(i / 8));
      pm_as[i] = is_pmadr & (ai == 6'(i));
      pm_rd[8*(i%8) +: 8] = pm_rd[8*(i%8) +: 8] | ({8{pm_cs[i]}} & {pm_l[i], 2'b00, pm_a[i], pm_x[i], pm_w[i], pm_r[i]});
      pm_rd = pm_rd | ({64{pm_as[i]}} & 64'({pm_ad[i][PMAW-1:1], pm_a[i][1] ? {pm_ad[i][0], 9'h1ff} : 10'd0}));
    end
  end
  always_comb
    for (int i = 0; i < PMP_N; i++)
      pmp[i] = '{
          l: pm_l[i],
          x: pm_x[i],
          w: pm_w[i],
          r: pm_r[i],
          napot: pm_a[i][1],
          tor: (pm_a[i] == 2'd1),
          addr: pm_ad[i][PMAW-1:1],
          mask: pm_mk[i]
      };

  // ------------------------------------------------ performance monitoring (Zihpm, Sscofpmf, Smcntrpmf)
  // mhpmevent: the lowest bits choose the event, see hpm_ev; 62:60: does not count in M, S, U mode; 63: the counter has
  // overflowed.  The overflow raises an interrupt if bit 63 was clear.  mcyclecfg and minstretcfg have 62:60 for cycle and instret.
  // Three steps, because there are many events: a register for all of them (hpm_q), the choice of each counter (hp_a), the sum.
  logic [4:0] cidx;
  assign cidx = ex_addr[4:0];
  evt_t hpm_q;
  logic [1:0] prv_q;  // mode of these events
  logic hpm_on;
  logic [HPM_N-1:0][EVT_S-1:0] hp_sel;
  logic [HPM_N-1:0][EVT_W-1:0] hp_a;  // to be added in this cycle
  logic [HPM_N-1:0] hp_of, hp_ih;  // hp_ih: mcountinhibit
  logic [HPM_N-1:0][2:0] hp_md;  // modes in which it does not count: M, S, U
  logic [2:0] cy_md, ir_md;
  function automatic logic muted(input logic [2:0] md, input logic [1:0] m);
    return (m == PRV_M) ? md[2] : (m == PRV_S) ? md[1] : md[0];
  endfunction
  logic [HPM_N-1:0][63:0] hp_c;
  logic [HPM_N-1:0][64:0] hp_n;
  logic [HPM_N-1:0] hp_x;  // selected by the address of the CSR instruction, for all of its three groups
  logic [31:0] hp_ofv, hp_ihv;
  logic [63:0] hp_crd, hp_erd;
  always_comb begin
    hp_ofv = '0;
    hp_ihv = '0;
    hp_crd = '0;
    hp_erd = '0;
    for (int i = 0; i < HPM_N; i++) begin
      hp_x[i] = cidx == 5'(i + 3);
      hp_n[i] = {1'b0, hp_c[i]} + 65'(hp_a[i]);
      hp_ofv[i+3] = hp_of[i];
      hp_ihv[i+3] = hp_ih[i];
      hp_crd |= {64{hp_x[i]}} & hp_c[i];
      hp_erd |= {64{hp_x[i]}} & {hp_of[i], hp_md[i], 60'(hp_sel[i])};
    end
    hp_ihv[2] = ih_ir;
    hp_ihv[0] = ih_cy;
  end
  function automatic logic [63:0] sx(input vpc_t p);
    return {{24{p[VAW-1]}}, p};
  endfunction
  // --------------------------------------------------------------------- read
  logic known, priv_ok;
  logic [63:0] rv;
  logic is_ctr, is_dbg;
  always_comb begin
    known  = 1'b1;
    rv     = '0;
    is_ctr = 1'b0;
    is_dbg = 1'b0;
    case (ex_addr)
      12'h001: rv = {59'd0, fflags_e};
      12'h002: rv = {61'd0, r_frm};
      12'h003: rv = {56'd0, r_frm, fflags_e};
      12'h100: rv = mstatus & SST_MASK;
      12'h104: rv = {50'd0, mie & mideleg};
      12'h105: rv = stvec;
      12'h106: rv = {32'd0, scounteren};
      12'h10A: rv = {30'd0, se_pmm, 24'd0, se_cbze, se_cbcf, se_cbie, 3'd0, se_fiom};
      12'h140: rv = sscratch;
      12'h141: rv = sepc;
      12'h142: rv = scause;
      12'h143: rv = stval;
      12'h144: rv = {50'd0, mip & mideleg};
      12'h14D: rv = stimecmp;
      12'h180: rv = satp;
      12'h300: rv = mstatus;
      12'h301: rv = {2'd2, 36'd0, 26'h014_112F};  // RV64 IMAFDC + B + S + U
      12'h302: rv = {48'd0, medeleg};
      12'h303: rv = {50'd0, mideleg};
      12'h304: rv = {50'd0, mie};
      12'h305: rv = mtvec;
      12'h306: rv = {32'd0, mcounteren};
      12'h30A:
      rv = {me_stce, me_pbmt, 28'd0, me_pmm, 24'd0, me_cbze, me_cbcf, me_cbie, 3'd0, me_fiom};
      12'h320: rv = {32'd0, hp_ihv};
      12'h321: rv = {1'b0, cy_md, 60'd0};
      12'h322: rv = {1'b0, ir_md, 60'd0};
      12'h340: rv = mscratch;
      12'h341: rv = mepc;
      12'h342: rv = mcause;
      12'h343: rv = mtval;
      12'h344: rv = {50'd0, mip};
      12'h747: rv = {30'd0, ms_pmm, 32'd0};  // mseccfg, without Smepmp
      12'h7A0, 12'h7A1, 12'h7A2, 12'h7A3: rv = '0;  // no triggers
      12'h7A4: rv = 64'd1;  // tinfo: no trigger here
      // bit 10: the counters stop in debug mode; there are no NMIs
      CSR_DCSR: begin
        rv = {
          32'd0,
          4'd4,
          12'd0,
          d_ebm,
          1'b0,
          d_ebs,
          d_ebu,
          d_stepie,
          1'b1,
          1'b0,
          d_cause,
          1'b0,
          d_mprv,
          1'b0,
          d_step,
          d_prv
        };
        is_dbg = 1'b1;
      end
      CSR_DPC: begin
        rv = sx(dpc);
        is_dbg = 1'b1;
      end
      CSR_DSCR0: begin
        rv = dscr0;
        is_dbg = 1'b1;
      end
      CSR_DSCR1: begin
        rv = dscr1;
        is_dbg = 1'b1;
      end
      CSR_DDATA: begin
        rv = dbg_req.data;
        is_dbg = 1'b1;
      end
      CSR_DTMP: begin
        rv = dtmp;
        is_dbg = 1'b1;
      end
      12'hB00: rv = mcycle;
      12'hB02: rv = minstret;
      12'hC00: begin
        rv = mcycle;
        is_ctr = 1'b1;
      end
      12'hC01: begin
        rv = mtime_q;
        is_ctr = 1'b1;
      end
      12'hC02: begin
        rv = minstret;
        is_ctr = 1'b1;
      end
      12'hDA0: rv = {32'd0, hp_ofv & ((prv == PRV_M) ? '1 : mcounteren)};  // scountovf
      12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15: rv = '0;
      default: begin
        if (ex_addr[11:5] == 7'b1011000 && cidx > 5'd2) rv = hp_crd;  // mhpmcounter3-31
        else if (ex_addr[11:5] == 7'b0011001 && cidx > 5'd2) rv = hp_erd;  // mhpmevent3-31
        else if (ex_addr[11:5] == 7'b1100000 && cidx > 5'd2) begin
          rv = hp_crd;
          is_ctr = 1'b1;
        end else if (is_pmcfg | is_pmadr) rv = pm_rd;
        else known = 1'b0;
      end
    endcase
    priv_ok = (prv >= ex_addr[9:8]) & (dbg | ~is_dbg);
    if (is_ctr) begin
      if (prv != PRV_M && !mcounteren[cidx]) priv_ok = 1'b0;
      if (prv == PRV_U && !scounteren[cidx]) priv_ok = 1'b0;
    end
    if (ex_addr == 12'h180 && prv == PRV_S && s_tvm) priv_ok = 1'b0;
    if (ex_addr == 12'h14D && prv != PRV_M && !(mcounteren[1] && me_stce)) priv_ok = 1'b0;
    if (ex_addr[11:2] == 10'd0 && fs_off) priv_ok = 1'b0;
    if (ex_addr[11:10] == 2'b11 && !ex_nowr) priv_ok = 1'b0;  // read-only space
    ex_rd  = rv;
    ex_ill = ~known | ~priv_ok;
  end

  logic [63:0] wv, base;
  logic we;
  always_comb begin
    base = rv;
    // read-modify-write must not latch the external SEIP level
    if (ex_addr == 12'h344) base[9] = r_seip;
    case (ex_f3[1:0])
      2'd1:    wv = ex_wd;
      2'd2:    wv = base | ex_wd;
      default: wv = base & ~ex_wd;
    endcase
    we = ex_v & ~ex_nowr & ~ex_ill;
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      hpm_q <= '0;
      prv_q <= PRV_M;
      hpm_on <= 1'b0;
      hp_sel <= '0;
      {hp_of, hp_ih} <= '0;
      hp_md <= '0;
      hp_a <= '0;
      hp_c <= '0;
      {cy_md, ir_md} <= '0;
      r_lcofip <= 1'b0;
      ih_cy <= 1'b0;
      ih_ir <= 1'b0;
    end else begin
      hpm_q  <= hpm_ev;
      prv_q  <= prv;
      hpm_on <= ~dbg;
      if (we && ex_addr == 12'h320) begin
        ih_cy <= wv[0];
        ih_ir <= wv[2];
      end
      if (we && ex_addr == 12'h321) cy_md <= wv[62:60];
      if (we && ex_addr == 12'h322) ir_md <= wv[62:60];
      if (we && (ex_addr == 12'h344 || (ex_addr == 12'h144 && mideleg[13]))) r_lcofip <= wv[13];
      for (int i = 0; i < HPM_N; i++) begin
        logic of;  // an overflow in the cycle of the instruction comes behind it
        of = hp_of[i];
        hp_a[i] <= evt_num(
            hpm_q, hp_sel[i]
        ) & {EVT_W{hpm_on & ~hp_ih[i] & ~muted(
            hp_md[i], prv_q
        )}};
        hp_c[i] <= hp_n[i][63:0];
        if (we && ex_addr[11:5] == 7'b0011001 && hp_x[i]) begin
          of = wv[63];
          {hp_of[i], hp_md[i]} <= wv[63:60];
          hp_sel[i] <= wv[EVT_S-1:0];
        end
        if (we && ex_addr == 12'h320) hp_ih[i] <= wv[i+3];
        if (we && ex_addr[11:5] == 7'b1011000 && hp_x[i]) begin
          hp_c[i] <= wv;
          hp_a[i] <= '0;  // happened before the instruction
        end else if (hp_n[i][64]) begin
          hp_of[i] <= 1'b1;
          if (!of) r_lcofip <= 1'b1;
        end
      end
    end

  // The mask of a NAPOT region follows its address one cycle later; the write flushes the pipeline, so nobody sees it.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      pm_l <= '0;
      pm_x <= '0;
      pm_w <= '0;
      pm_r <= '0;
      pm_a <= '0;
      pm_ad <= '0;
      pm_mk <= '0;
      pmp_upd <= 1'b0;
    end else begin
      pmp_upd <= we & (is_pmcfg | is_pmadr);
      for (int i = 0; i < PMP_N; i++) begin
        logic [7:0] c;
        logic       lk;
        c = wv[8*(i%8)+:8];
        // a locked TOR entry locks the address below it as well
        lk = pm_l[i] | ((i + 1 < PMP_N) ? pm_l[(i + 1 < PMP_N) ? i+1 : 0] & (pm_a[(i + 1 < PMP_N) ? i+1 : 0] == 2'd1) : 1'b0);
        if (we & pm_cs[i] & ~pm_l[i]) begin
          pm_l[i] <= c[7];
          pm_x[i] <= c[2];
          pm_w[i] <= c[1] & c[0];
          pm_r[i] <= c[0];
          pm_a[i] <= {c[4], c[4] | c[3]};  // there are no 4-byte regions: NA4 becomes NAPOT
        end
        if (we & pm_as[i] & ~lk) pm_ad[i] <= wv[9+:PMAW];
        for (int k = 0; k < PAW - 12; k++)
        pm_mk[i][12+k] <= &(pm_ad[i] | ~PMAW'((64'd2 << k) - 64'd1));
      end
    end

  // --------------------------------------------------------------- interrupts
  logic [13:0] im, is;
  logic ipm, ips, deleg;
  logic [4:0] icode;
  function automatic logic [4:0] prio(input logic [13:0] p);
    if (p[11]) return 5'd11;
    else if (p[3]) return 5'd3;
    else if (p[7]) return 5'd7;
    else if (p[9]) return 5'd9;
    else if (p[1]) return 5'd1;
    else if (p[5]) return 5'd5;
    else return 5'd13;
  endfunction
  always_comb begin
    im    = mip & mie & ~mideleg;
    is    = mip & mie & mideleg;
    ipm   = (|im) & ((prv != PRV_M) | s_mie) & ~dbg & (~d_step | d_stepie);
    ips   = (|is) & ((prv == PRV_U) | ((prv == PRV_S) & s_sie)) & ~dbg & (~d_step | d_stepie);
    icode = ipm ? prio(im) : prio(is);
  end

  // --------------------------------------------------------------------- traps
  logic tr_s, d_int, d_ent, d_ret;
  logic [63:0] tv;
  logic        tv_bad;
  // Debug mode is entered at an ebreak, or where an interrupt could be taken: a request to halt uses the marker of the
  // interrupts, a finished step stops the instruction behind it.  In debug mode every exception ends the program.
  assign d_int    = ev_int & (halt_q | ev_stp);
  assign d_ent    = d_int | (ev_trap & ev_brk & ebk_q);
  assign d_ret    = dbg & (ev_trap | ev_xret);
  assign ev_park  = d_ent | d_ret;
  assign tr_int   = ev_int & (ipm | ips) & ~d_int;
  assign tr_v     = (ev_trap & ~(ev_brk & ebk_q) & ~dbg) | tr_int;
  assign tr_cause = ev_trap ? ev_cause : icode;
  always_comb begin
    deleg   = ev_trap ? medeleg[ev_cause[3:0]] : ~ipm;
    tr_s    = (prv != PRV_M) & deleg;
    ev_take = tr_v | (ev_xret & ~dbg);
    tv      = tr_s ? stvec : mtvec;
    tv_bad  = (tv[63:39] != {25{tv[38]}}) & (tv[63:39] != 25'd0);  // see pc_fit
    if (tr_v) begin
      ev_tgt = {tv[VAW-1:2], 2'b00};
      if (tv[0] && tr_int) ev_tgt = ev_tgt + {33'd0, tr_cause, 2'b00};
      ev_tgt = tv_bad ? {~ev_tgt[38], ev_tgt[38:0]} : ev_tgt;          // behind the sum: it can change bit 38
    end else
      ev_tgt = ev_xret_m ? pc_fit(mepc[63:39], mepc[VAW-1:0]) : pc_fit(sepc[63:39], sepc[VAW-1:0]);
  end


  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      prv <= PRV_M;
      {s_mie, s_sie, s_mpie, s_spie, s_spp, s_mprv, s_sum, s_mxr, s_tvm, s_tw, s_tsr} <= '0;
      s_mpp <= '0;
      s_fs <= '0;
      medeleg <= '0;
      mideleg <= '0;
      mie <= '0;
      {r_ssip, r_stip, r_seip} <= '0;
      mtvec <= '0;
      stvec <= '0;
      mscratch <= '0;
      sscratch <= '0;
      mepc <= '0;
      sepc <= '0;
      mcause <= '0;
      scause <= '0;
      mtval <= '0;
      stval <= '0;
      mcounteren <= '0;
      scounteren <= '0;
      me_fiom <= 1'b0;
      se_fiom <= 1'b0;
      me_stce <= 1'b0;
      {me_cbcf, me_cbie, se_cbcf, se_cbie, me_cbze, se_cbze, me_pbmt} <= '0;
      {ms_pmm, me_pmm, se_pmm} <= '0;
      satp <= '0;
      stimecmp <= '1;
      mcycle <= '0;
      minstret <= '0;
      fflags <= '0;
      r_frm <= '0;
      irskip <= 1'b0;
      ic_q <= '0;
      mtime_q <= '0;
      irq_s <= '0;
      {stip_q, msip_q, mtip_q, meip_q, seip_q} <= '0;
      int_pend <= 1'b0;
      {dbg, d_ebm, d_ebs, d_ebu, d_stepie, d_mprv, d_step, ebk_q, halt_q} <= '0;
      d_cause <= '0;
      d_prv <= PRV_M;
      dpc <= '0;
      dscr0 <= '0;
      dscr1 <= '0;
      dtmp <= '0;
    end else begin
      irq_s <= {irq_msip, irq_mtip, irq_meip, irq_seip};
      {msip_q, mtip_q, meip_q, seip_q} <= irq_s;
      mtime_q <= mtime;
      stip_q <= (mtime_q >= stimecmp);
      halt_q <= dbg_req.haltreq & ~dbg;
      ebk_q <= ((prv == PRV_M) ? d_ebm : (prv == PRV_S) ? d_ebs : d_ebu) & ~dbg;
      int_pend <= ipm | ips | (halt_q & ~dbg);
      mcycle <= mcycle + {63'd0, ~dbg & ~ih_cy & ~muted(
          cy_md, prv
      )};  // not 64'(~dbg): Verilator extends before it inverts
      // CSR instructions execute as the oldest instruction, some cycles after the last commit: ic_q is zero then (a_ic)
      ic_q <= dbg ? '0 : ($clog2(DW + 1))'($countones(c_v)) - ($clog2(DW + 1))'(c_v[0] & irskip);
      if (!ih_ir && !muted(ir_md, prv_q)) minstret <= minstret + 64'(ic_q);
      if (c_v[0]) irskip <= 1'b0;
      fflags <= fflags_e;
      s_fs   <= fs_e;

      if (we) begin
        case (ex_addr)
          12'h001: begin
            fflags <= wv[4:0];
            s_fs   <= 2'd3;
          end
          12'h002: begin
            r_frm <= wv[2:0];
            s_fs  <= 2'd3;
          end
          12'h003: begin
            fflags <= wv[4:0];
            r_frm  <= wv[7:5];
            s_fs   <= 2'd3;
          end
          12'h100: begin
            s_sie  <= wv[1];
            s_spie <= wv[5];
            s_spp  <= wv[8];
            s_fs   <= wv[14:13];
            s_sum  <= wv[18];
            s_mxr  <= wv[19];
          end
          12'h104:   mie <= (mie & ~mideleg) | (wv[13:0] & mideleg);
          12'h105:   stvec <= wv & ~64'd2;
          12'h106:   scounteren <= wv[31:0];
          12'h10A: begin
            se_fiom <= wv[0];
            se_cbcf <= wv[6];
            se_cbze <= wv[7];
            se_cbie <= (wv[5:4] == 2'd2) ? 2'd0 : wv[5:4];
            se_pmm  <= pmm_fit(wv[33:32]);
          end
          12'h140:   sscratch <= wv;
          12'h141:   sepc <= wv & ~64'd1;
          12'h142:   scause <= wv;
          12'h143:   stval <= wv;
          12'h144:   if (mideleg[1]) r_ssip <= wv[1];
          12'h14D: begin
            stimecmp <= wv;
            stip_q   <= 1'b0;
          end  // compared in the next cycle
          12'h180:   if (wv[63:60] == 4'd0 || wv[63:60] == 4'd8) satp <= wv;
          12'h300: begin
            s_sie  <= wv[1];
            s_mie  <= wv[3];
            s_spie <= wv[5];
            s_mpie <= wv[7];
            s_spp  <= wv[8];
            s_mpp  <= (wv[12:11] == 2'd2) ? 2'd0 : wv[12:11];
            s_fs   <= wv[14:13];
            s_mprv <= wv[17];
            s_sum  <= wv[18];
            s_mxr  <= wv[19];
            s_tvm  <= wv[20];
            s_tw   <= wv[21];
            s_tsr  <= wv[22];
          end
          12'h302:   medeleg <= wv[15:0] & 16'hB3FE;  // a misaligned fetch cannot happen with C
          12'h303:   mideleg <= wv[13:0] & 14'h2222;
          12'h304:   mie <= wv[13:0] & 14'h2AAA;
          12'h305:   mtvec <= wv & ~64'd2;
          12'h306:   mcounteren <= wv[31:0];
          12'h30A: begin
            me_fiom <= wv[0];
            me_cbcf <= wv[6];
            me_cbze <= wv[7];
            me_pbmt <= wv[62];
            me_cbie <= (wv[5:4] == 2'd2) ? 2'd0 : wv[5:4];
            me_pmm  <= pmm_fit(wv[33:32]);
            me_stce <= wv[63];
          end
          12'h340:   mscratch <= wv;
          12'h341:   mepc <= wv & ~64'd1;
          12'h342:   mcause <= wv;
          12'h343:   mtval <= wv;
          12'h344: begin
            r_ssip <= wv[1];
            r_stip <= me_stce ? r_stip : wv[5];
            r_seip <= wv[9];
          end
          12'h747:   ms_pmm <= pmm_fit(wv[33:32]);
          CSR_DCSR: begin
            d_ebm <= wv[15];
            d_ebs <= wv[13];
            d_ebu <= wv[12];
            d_stepie <= wv[11];
            d_mprv <= wv[4];
            d_step <= wv[2];
            d_prv <= (wv[1:0] == 2'd2) ? PRV_U : wv[1:0];
          end
          CSR_DPC:   dpc <= pc_fit(wv[63:39], {wv[VAW-1:1], 1'b0});
          CSR_DSCR0: dscr0 <= wv;
          CSR_DSCR1: dscr1 <= wv;
          CSR_DTMP:  dtmp <= wv;
          12'hB00:   mcycle <= wv;
          12'hB02: begin
            minstret <= wv;
            irskip   <= 1'b1;
          end
          default:   ;
        endcase
      end

      if (tr_v) begin
        if (tr_s) begin
          sepc <= sx(ev_pc);
          scause <= {tr_int, 58'd0, tr_cause};
          stval <= tr_int ? '0 : ev_tval;
          s_spie <= s_sie;
          s_sie <= 1'b0;
          s_spp <= prv[0];
          prv <= PRV_S;
        end else begin
          mepc <= sx(ev_pc);
          mcause <= {tr_int, 58'd0, tr_cause};
          mtval <= tr_int ? '0 : ev_tval;
          s_mpie <= s_mie;
          s_mie <= 1'b0;
          s_mpp <= prv;
          prv <= PRV_M;
        end
      end else if (ev_xret & ~dbg) begin
        if (ev_xret_m) begin
          prv <= s_mpp;
          s_mie <= s_mpie;
          s_mpie <= 1'b1;
          s_mpp <= PRV_U;
          if (s_mpp != PRV_M) s_mprv <= 1'b0;
        end else begin
          prv <= {1'b0, s_spp};
          s_sie <= s_spie;
          s_spie <= 1'b1;
          s_spp <= 1'b0;
          s_mprv <= 1'b0;
        end
      end

      if (d_ent) begin
        dbg <= 1'b1;
        d_prv <= prv;
        prv <= PRV_M;
        dpc <= ev_pc;
        d_cause <= ~d_int ? 3'd1 : ~halt_q ? 3'd4 : dbg_req.rsthalt ? 3'd5 : 3'd3;       // ebreak, step, reset, request
      end else if (dbg_req.resume) begin
        dbg <= 1'b0;
        prv <= d_prv;
        if (d_prv != PRV_M) s_mprv <= 1'b0;
      end
    end
  end

  assign step    = d_step & ~dbg;
  assign dbg_rv  = dbg_req.resume | dbg_req.go;
  assign dbg_rpc = dbg_req.resume ? dpc : {DBG_PC[VAW-1:4], dbg_req.go3 ? 4'hC : 4'h0};
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      dbg_rsp.done <= 1'b0;
      dbg_rsp.exc <= 1'b0;
      dbg_rsp.exc_pb <= 1'b0;
    end else begin
      dbg_rsp.done <= d_ret;
      dbg_rsp.exc <= ~(ev_trap & ev_brk);
      dbg_rsp.exc_pb <= ev_pc[5];
    end
  assign dbg_rsp.halted = dbg;
  assign dbg_rsp.dacc   = ex_v & (ex_addr == CSR_DDATA);
  assign dbg_rsp.dwe    = we & (ex_addr == CSR_DDATA);
  assign dbg_rsp.dwd    = wv;

`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (rst_n & ex_v)
      a_ic :
      assert (ic_q == '0)
      else $error("CSR instruction before minstret is complete");
`endif
endmodule
