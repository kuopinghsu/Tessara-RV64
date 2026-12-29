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
// lv_mmu : second-level TLB and page table walker (Sv39), shared by fetch and load/store unit
//
// Serves one miss of the first-level TLBs at a time, the data side first.  It looks into the
// second-level TLB and then, if necessary, walks through up to three levels of the page table.  The
// result is an entry for the TLB that asked, or a page fault or access fault.
//
//   * Second-level TLB: 4 KiB pages, 512 entries, 4-way.  The entries are in an SRAM macro, the
//     valid bits in flip-flops, and the ways are replaced in turn
//   * Pages of 64 KiB (Svnapot), larger ones and pages that are not cached (Svpbmt) are only in the
//     first-level TLBs
//   * Page table entries are read through the data cache (pt_*)
//   * A/D bits are not updated by hardware (Svade): a clear bit raises a page fault
//   * A flush during a walk makes its result void
// ============================================================================
module lv_mmu
  import lv_pkg::*;
(
    input  logic                clk,
    input  logic                rst_n,
    input  logic      [PAW-1:0] dram_end,
    input  logic                flush,
    input  vmctx_t              ivm,
    dvm,
    input  logic                pbmte,     // the entries may choose the memory type
    // instruction side
    input  logic                i_req,
    input  logic      [   26:0] i_vpn,
    output logic                i_ack,
    i_done,
    // data side
    input  logic                d_req,
    input  logic      [   26:0] d_vpn,
    input  logic                d_st,
    output logic                d_ack,
    d_done,
    // shared response
    output logic                flt,
    output logic      [    4:0] cause,
    output logic                i_fill,
    d_fill,
    output tlbe_t               ent,
    // page table reads
    output logic                pt_req,
    output logic      [PAW-1:0] pt_pa,
    input  logic                pt_rsp,
    input  logic      [   63:0] pt_data,
    input  logic                pt_err,
    output logic                ev_walk,
    // translations when they are finished: from the second level, by a walk
    output ev_mm_t              ev_mm,
    // SRAM macro of the second-level TLB
    output stlb_req_t           stlb_req,
    input  stlb_rd_t            stlb_rd
);
  typedef enum logic [2:0] {
    S_IDLE,
    S_L2RD,
    S_L2W,
    S_L2CK,
    S_REQ,
    S_CHK,
    S_DONE
  } st_e;
  st_e st;
  logic isd, stale;
  logic   [26:0] vpn;
  logic   [ 1:0] acc;
  vmctx_t        cx;
  logic   [ 1:0] lvl;
  logic   [43:0] base;
  logic   [63:0] pte;
  logic          perr;
  logic r_flt, r_acc, r_fill;
  tlbe_t r_ent;

  // ------------------------------------------------------------ second level
  localparam int unsigned SW = STLB_IW;
  logic [STLB_WAYS-1:0][STLB_SETS-1:0] sval;
  logic [STLB_WAYS-1:0] srv, swm;
  stlbe_t [STLB_WAYS-1:0] srd;
  stlbe_t                 swd;
  logic                   swe;
  logic                   l2h_q;
  logic   [          1:0] swp;  // round-robin way
  assign stlb_req.en    = swe | (st == S_L2RD);
  assign stlb_req.we    = swe;
  assign stlb_req.wmask = swm;
  assign stlb_req.addr  = vpn[SW-1:0];
  assign stlb_req.wdata = {STLB_WAYS{swd}};
  always_ff @(posedge clk) if (st == S_L2W) srd <= stlb_rd;
  assign swm = STLB_WAYS'(1) << swp;
  assign swe = (st == S_DONE) & r_fill & (r_ent.lvl == 2'd0) & ~r_ent.nap & ~r_ent.nc & ~stale & ~flush & ~l2h_q;
  always_comb begin
    swd.tag = vpn[26:SW];
    swd.asid = cx.asid;
    swd.g = r_ent.g;
    swd.ppn = r_ent.ppn;
    swd.u = r_ent.u;
    swd.r = r_ent.r;
    swd.w = r_ent.w;
    swd.x = r_ent.x;
    swd.d = r_ent.d;
  end
  logic  l2h;
  tlbe_t l2e;
  always_comb begin
    l2h = 1'b0;
    l2e = '0;
    for (int w = 0; w < STLB_WAYS; w++)
    if (srv[w] && srd[w].tag == vpn[26:SW] && (srd[w].g || srd[w].asid == cx.asid)) begin
      l2h      = 1'b1;
      l2e.ppn  = srd[w].ppn;
      l2e.u    = srd[w].u;
      l2e.r    = srd[w].r;
      l2e.w    = srd[w].w;
      l2e.x    = srd[w].x;
      l2e.d    = srd[w].d;
      l2e.g    = srd[w].g;
      l2e.lvl  = 2'd0;
      l2e.asid = cx.asid;
      l2e.vpn  = vpn;
    end
    // a permission miss is confirmed by a walk
    if (!perm_ok(l2e, acc, cx.prv, cx.sum, cx.mxr)) l2h = 1'b0;
  end

  // ------------------------------------------------------------------ walker
  logic [8:0] vidx;
  assign vidx  = (lvl == 2'd2) ? vpn[26:18] : (lvl == 2'd1) ? vpn[17:9] : vpn[8:0];
  assign pt_pa = {base[27:0], vidx, 3'b000};
  logic pa_bad;
  assign pa_bad = (base[43:28] != '0) | ~pa_cacheable(pt_pa, dram_end);
  assign pt_req = (st == S_REQ) & ~pa_bad;

  logic p_v, p_r, p_w, p_x, p_u, p_g, p_a, p_d, p_leaf, p_bad, p_misal;
  tlbe_t pe;
  assign {p_d, p_a, p_g, p_u, p_x, p_w, p_r, p_v} = pte[7:0];
  assign p_leaf = p_r | p_x;
  // Svpbmt: 1 is memory that is not cached, 2 a device; both are accessed in the same way, see lv_lsu.sv
  logic p_n, p_nb;
  logic [1:0] p_mt;
  assign {p_n, p_mt} = pte[63:61];
  assign p_nb = p_n & ((lvl != 2'd0) | (pte[13:10] != 4'b1000));  // only 64 KiB
  assign p_bad = ~p_v | (~p_r & p_w) | (|pte[60:54]) | (~p_leaf & (p_a | p_d | p_u | p_n | (|p_mt))) |
                 p_nb | ((|p_mt) & (~pbmte | (&p_mt)));
  assign p_misal = (lvl == 2'd2) ? (|pte[27:10]) : (lvl == 2'd1) ? (|pte[18:10]) : 1'b0;
  always_comb begin
    pe.ppn = pte[37:10];
    pe.u = p_u;
    pe.r = p_r;
    pe.w = p_w;
    pe.x = p_x;
    pe.d = p_d;
    pe.g = p_g;
    pe.lvl = lvl;
    pe.nap = p_n;
    pe.nc = |p_mt;
    pe.asid = cx.asid;
    pe.vpn = vpn;
  end

  assign i_ack = (st == S_IDLE) & i_req & ~d_req & ~flush;
  assign d_ack = (st == S_IDLE) & d_req & ~flush;
  assign i_done = (st == S_DONE) & ~isd;
  assign d_done = (st == S_DONE) & isd;
  assign flt = r_flt & ~stale & ~flush;
  assign i_fill = i_done & r_fill & ~stale & ~flush;
  assign d_fill = d_done & r_fill & ~stale & ~flush;
  assign ent = r_ent;
  assign cause   = r_acc ? ((acc == ACC_X) ? EXC_IACCESS : (acc == ACC_R) ? EXC_LACCESS : EXC_SACCESS)
                         : ((acc == ACC_X) ? EXC_IPAGE   : (acc == ACC_R) ? EXC_LPAGE   : EXC_SPAGE);
  assign ev_walk = (st == S_L2CK) & ~l2h;
  assign ev_mm = '{
          l2i: i_done & l2h_q,
          l2d: d_done & l2h_q,
          wki: i_done & ~l2h_q,
          wkd: d_done & ~l2h_q,
          walk: (st == S_REQ) | (st == S_CHK)
      };

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE;
      isd <= 1'b0;
      stale <= 1'b0;
      vpn <= '0;
      acc <= '0;
      cx <= '0;
      lvl <= '0;
      base <= '0;
      pte <= '0;
      perr <= 1'b0;
      r_flt <= 1'b0;
      r_acc <= 1'b0;
      r_fill <= 1'b0;
      r_ent <= '0;
      sval <= '0;
      srv <= '0;
      swp <= '0;
      l2h_q <= 1'b0;
    end else begin
      if (flush) stale <= 1'b1;
      case (st)
        S_IDLE:
        if (i_ack | d_ack) begin
          st <= S_L2RD;
          isd <= d_ack;
          stale <= 1'b0;
          vpn <= d_ack ? d_vpn : i_vpn;
          acc <= d_ack ? (d_st ? ACC_W : ACC_R) : ACC_X;
          cx <= d_ack ? dvm : ivm;
          r_flt <= 1'b0;
          r_acc <= 1'b0;
          r_fill <= 1'b0;
          l2h_q <= 1'b0;
        end
        S_L2RD: begin
          for (int w = 0; w < STLB_WAYS; w++) srv[w] <= sval[w][vpn[SW-1:0]];
          st <= S_L2W;
        end
        S_L2W:   st <= S_L2CK;
        S_L2CK: begin
          lvl   <= 2'd2;
          base  <= cx.ppn;
          r_ent <= l2e;  // counts only with r_fill: must not wait for the permissions
          if (l2h) begin
            st <= S_DONE;
            r_fill <= 1'b1;
            l2h_q <= 1'b1;
          end else st <= S_REQ;
        end
        S_REQ: begin
          if (pa_bad) begin
            st <= S_DONE;
            r_flt <= 1'b1;
            r_acc <= 1'b1;
          end else if (pt_rsp) begin
            st   <= S_CHK;
            pte  <= pt_data;
            perr <= pt_err;
          end
        end
        S_CHK: begin
          st <= S_DONE;
          r_ent <= pe;
          if (perr) begin
            r_flt <= 1'b1;
            r_acc <= 1'b1;
          end else if (p_bad) r_flt <= 1'b1;
          else if (!p_leaf) begin
            if (lvl == 2'd0) r_flt <= 1'b1;
            else begin
              st   <= S_REQ;
              lvl  <= lvl - 1'b1;
              base <= pte[53:10];
            end
          end else if (p_misal || !p_a || !perm_ok(pe, acc, cx.prv, cx.sum, cx.mxr)) r_flt <= 1'b1;
          else if (pte[53:38] != '0) begin
            r_flt <= 1'b1;
            r_acc <= 1'b1;
          end else r_fill <= 1'b1;
        end
        default: st <= S_IDLE;
      endcase
      if (flush) sval <= '0;
      else if (swe) begin
        for (int w = 0; w < STLB_WAYS; w++) if (swm[w]) sval[w][vpn[SW-1:0]] <= 1'b1;
        swp <= swp + 1'b1;
      end
    end
  end
endmodule
