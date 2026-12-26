// ============================================================================
// CSR file, trap entry/return and interrupt selection
// ============================================================================
module lv_csr
  import lv_pkg::*;
(
    input  logic               clk,
    input  logic               rst_n,
    // platform
    input  logic   [     63:0] mtime,
    input  logic               irq_msip,
    irq_mtip,
    irq_meip,
    irq_seip,
    // CSR instruction, executed when it is the oldest instruction
    input  logic               ex_v,
    input  logic   [      2:0] ex_f3,
    input  logic   [     11:0] ex_addr,
    input  logic               ex_nowr,    // csrrs/csrrc with x0 / zimm 0
    input  logic   [     63:0] ex_wd,
    output logic   [     63:0] ex_rd,
    output logic               ex_ill,
    // commit
    input  logic   [      1:0] c_v,
    input  logic   [      4:0] c_fflags,
    input  logic               c_fpdirty,
    // events
    input  logic               ev_trap,
    ev_int,
    ev_xret,
    ev_xret_m,
    input  logic   [      4:0] ev_cause,
    input  logic   [     63:0] ev_tval,
    input  vpc_t               ev_pc,
    output logic               ev_take,
    output vpc_t               ev_tgt,
    output logic               tr_int,     // trace: an interrupt trap is taken
    output logic   [      4:0] tr_cause,
    // machine state
    output logic   [      1:0] prv,
    output vmctx_t             ivm,        // fetch translation context
    output vmctx_t             dvm,        // data translation context
    output logic               fs_off,
    output logic   [      2:0] frm,
    output logic               tvm,
    tw,
    tsr,
    output pmpe_t  [PMP_N-1:0] pmp,        // physical memory protection
    output logic               pmp_upd,    // ... was written: translations are void
    output logic               int_pend,
    output logic               wfi_wake
);
  // --------------------------------------------------------------- registers
  logic s_mie, s_sie, s_mpie, s_spie, s_spp, s_mprv, s_sum, s_mxr, s_tvm, s_tw, s_tsr;
  logic [1:0] s_mpp, s_fs;
  logic [15:0] medeleg;
  logic [11:0] mideleg, mie;
  logic r_ssip, r_stip, r_seip;
  logic [63:0] mtvec, stvec, mscratch, sscratch, mepc, sepc, mcause, scause, mtval, stval;
  logic [31:0] mcounteren, scounteren;
  logic me_fiom, se_fiom, me_stce;
  logic [63:0] satp, stimecmp, mcycle, minstret;
  logic [4:0] fflags;
  logic [2:0] r_frm;
  logic       irskip;
  logic stip_q, msip_q, mtip_q, meip_q, seip_q;

  logic [11:0] mip;
  assign mip = {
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
  assign tw = s_tw;
  assign tsr = s_tsr;
  assign wfi_wake = |(mip & mie);

  always_comb begin
    ivm.prv  = prv;
    ivm.sum  = 1'b0;
    ivm.mxr  = 1'b0;
    ivm.vm   = satp[63];
    ivm.asid = satp[59:44];
    ivm.ppn  = satp[43:0];
    dvm      = ivm;
    dvm.prv  = s_mprv ? s_mpp : prv;
    dvm.sum  = s_sum;
    dvm.mxr  = s_mxr;
    dvm.vm   = satp[63] & (dvm.prv != PRV_M);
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

  // --------------------------------------------------------------------- read
  logic known, priv_ok;
  logic [63:0] rv;
  logic is_ctr;
  logic [4:0] cidx;
  assign cidx = ex_addr[4:0];
  always_comb begin
    known  = 1'b1;
    rv     = '0;
    is_ctr = 1'b0;
    case (ex_addr)
      12'h001: rv = {59'd0, fflags_e};
      12'h002: rv = {61'd0, r_frm};
      12'h003: rv = {56'd0, r_frm, fflags_e};
      12'h100: rv = mstatus & SST_MASK;
      12'h104: rv = {52'd0, mie & mideleg};
      12'h105: rv = stvec;
      12'h106: rv = {32'd0, scounteren};
      12'h10A: rv = {63'd0, se_fiom};
      12'h140: rv = sscratch;
      12'h141: rv = sepc;
      12'h142: rv = scause;
      12'h143: rv = stval;
      12'h144: rv = {52'd0, mip & mideleg};
      12'h14D: rv = stimecmp;
      12'h180: rv = satp;
      12'h300: rv = mstatus;
      12'h301: rv = {2'd2, 36'd0, 26'h014_112F};  // RV64 IMAFDC + B + S + U
      12'h302: rv = {48'd0, medeleg};
      12'h303: rv = {52'd0, mideleg};
      12'h304: rv = {52'd0, mie};
      12'h305: rv = mtvec;
      12'h306: rv = {32'd0, mcounteren};
      12'h30A: rv = {me_stce, 62'd0, me_fiom};
      12'h320: rv = '0;  // mcountinhibit
      12'h340: rv = mscratch;
      12'h341: rv = mepc;
      12'h342: rv = mcause;
      12'h343: rv = mtval;
      12'h344: rv = {52'd0, mip};
      12'h7A0, 12'h7A1, 12'h7A2, 12'h7A3: rv = '0;  // no triggers
      12'h7A4: rv = 64'd1;  // tinfo: no trigger here
      12'hB00: rv = mcycle;
      12'hB02: rv = minstret;
      12'hC00: begin
        rv = mcycle;
        is_ctr = 1'b1;
      end
      12'hC01: begin
        rv = mtime;
        is_ctr = 1'b1;
      end
      12'hC02: begin
        rv = minstret;
        is_ctr = 1'b1;
      end
      12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15: rv = '0;
      default: begin
        if (ex_addr[11:5] == 7'b1011000 && cidx > 5'd2) rv = '0;  // mhpmcounter3-31
        else if (ex_addr[11:5] == 7'b0011001 && cidx > 5'd2) rv = '0;  // mhpmevent3-31
        else if (ex_addr[11:5] == 7'b1100000 && cidx > 5'd2) is_ctr = 1'b1;
        else if (is_pmcfg | is_pmadr) rv = pm_rd;
        else known = 1'b0;
      end
    endcase
    priv_ok = (prv >= ex_addr[9:8]);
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
  logic [11:0] im, is;
  logic ipm, ips, deleg;
  logic [4:0] icode;
  function automatic logic [4:0] prio(input logic [11:0] p);
    if (p[11]) return 5'd11;
    else if (p[3]) return 5'd3;
    else if (p[7]) return 5'd7;
    else if (p[9]) return 5'd9;
    else if (p[1]) return 5'd1;
    else return 5'd5;
  endfunction
  always_comb begin
    im    = mip & mie & ~mideleg;
    is    = mip & mie & mideleg;
    ipm   = (|im) & ((prv != PRV_M) | s_mie);
    ips   = (|is) & ((prv == PRV_U) | ((prv == PRV_S) & s_sie));
    icode = ipm ? prio(im) : prio(is);
  end

  // --------------------------------------------------------------------- traps
  logic tr_v, tr_s;
  logic [63:0] tv;
  assign tr_int   = ev_int & (ipm | ips);
  assign tr_v     = ev_trap | tr_int;
  assign tr_cause = ev_trap ? ev_cause : icode;
  always_comb begin
    deleg = ev_trap ? medeleg[ev_cause[3:0]] : ~ipm;
    tr_s = (prv != PRV_M) & deleg;
    ev_take = tr_v | ev_xret;
    tv = tr_s ? stvec : mtvec;
    if (tr_v) begin
      ev_tgt = {tv[VAW-1:2], 2'b00};
      if (tv[0] && tr_int) ev_tgt = ev_tgt + {33'd0, tr_cause, 2'b00};
    end else ev_tgt = ev_xret_m ? mepc[VAW-1:0] : sepc[VAW-1:0];
  end

  function automatic logic [63:0] sx(input vpc_t p);
    return {{24{p[VAW-1]}}, p};
  endfunction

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
      satp <= '0;
      stimecmp <= '1;
      mcycle <= '0;
      minstret <= '0;
      fflags <= '0;
      r_frm <= '0;
      irskip <= 1'b0;
      {stip_q, msip_q, mtip_q, meip_q, seip_q} <= '0;
      int_pend <= 1'b0;
    end else begin
      msip_q   <= irq_msip;
      mtip_q   <= irq_mtip;
      meip_q   <= irq_meip;
      seip_q   <= irq_seip;
      stip_q   <= (mtime >= stimecmp);
      int_pend <= ipm | ips;
      mcycle   <= mcycle + 64'd1;
      minstret <= minstret + 64'(c_v[0]) + 64'(c_v[1]) - 64'(irskip & c_v[0]);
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
          12'h104: mie <= (mie & ~mideleg) | (wv[11:0] & mideleg);
          12'h105: stvec <= wv & ~64'd2;
          12'h106: scounteren <= wv[31:0];
          12'h10A: se_fiom <= wv[0];
          12'h140: sscratch <= wv;
          12'h141: sepc <= wv & ~64'd1;
          12'h142: scause <= wv;
          12'h143: stval <= wv;
          12'h144: if (mideleg[1]) r_ssip <= wv[1];
          12'h14D: begin
            stimecmp <= wv;
            stip_q   <= (mtime >= wv);
          end
          12'h180: if (wv[63:60] == 4'd0 || wv[63:60] == 4'd8) satp <= wv;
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
          12'h302: medeleg <= wv[15:0] & 16'hB3FE;  // a misaligned fetch cannot happen with C
          12'h303: mideleg <= wv[11:0] & 12'h222;
          12'h304: mie <= wv[11:0] & 12'hAAA;
          12'h305: mtvec <= wv & ~64'd2;
          12'h306: mcounteren <= wv[31:0];
          12'h30A: begin
            me_fiom <= wv[0];
            me_stce <= wv[63];
          end
          12'h340: mscratch <= wv;
          12'h341: mepc <= wv & ~64'd1;
          12'h342: mcause <= wv;
          12'h343: mtval <= wv;
          12'h344: begin
            r_ssip <= wv[1];
            r_stip <= me_stce ? r_stip : wv[5];
            r_seip <= wv[9];
          end
          12'hB00: mcycle <= wv;
          12'hB02: begin
            minstret <= wv;
            irskip   <= 1'b1;
          end
          default: ;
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
      end else if (ev_xret) begin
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
    end
  end
endmodule
