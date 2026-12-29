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
// lv_fp_fma.sv : fused multiply-add for one format, fully pipelined, LAT = 2..8 cycles
//
//   stage 1  unpack, Booth array (carry-save product), exponent difference
//   stage 2  addend alignment
//   stage 3  addition of product and addend (sum and negated sum in parallel)
//   stage 4  leading-zero count, normalisation shift
//   stage 5  final normalisation, rounding
//
// Pipeline registers are placed on the cuts selected by LAT; latencies above five append plain
// delay stages.
//
//   lv_fp_fma  the unit; FMT is 1 for double and 0 for single precision.  Its seven operations are
//              the four fused ones, multiplication (a * b + 0) and addition or subtraction (a * 1 +
//              b)
//   lv_fp_reg  a pipeline register, or a wire if the cut is not selected; lv_fp_conv uses it too
// ============================================================================
module lv_fp_reg #(
    parameter int unsigned W = 1,
    parameter bit EN = 1'b1
) (
    input logic clk,
    input logic [W-1:0] d,
    output logic [W-1:0] q
);
  if (EN) begin : g_r
    always_ff @(posedge clk) q <= d;
  end else begin : g_w
    assign q = d;
  end
endmodule

module lv_fp_fma
  import lv_pkg::*;
  import lv_fp_pkg::*;
#(
    parameter bit          FMT = 1'b1,
    parameter int unsigned LAT = 5
) (
    input  logic        clk,
    input  logic [ 5:0] op,
    input  logic [ 2:0] rm,
    input  logic [63:0] a,
    b,
    c,
    output logic [63:0] y,
    output logic [ 4:0] flags
);
  localparam int unsigned EXP  = FMT ? 11 : 8;
  localparam int unsigned MAN  = FMT ? 52 : 23;
  localparam int unsigned P    = MAN + 1;
  localparam int unsigned BIAS = (1 << (EXP - 1)) - 1;
  localparam int unsigned EW   = EXP + 3;
  localparam int unsigned SW   = 3 * P + 4;             // sum width
  localparam int unsigned SHW  = $clog2(3 * P + 5);
  localparam int unsigned LW   = 2 * P + 3;             // where a leading one is searched
  // cuts after stage 1..4
  localparam bit          C1   = (LAT >= 3);
  localparam bit          C2   = (LAT >= 5);
  localparam bit          C3   = (LAT >= 4);
  localparam bit          C4   = (LAT >= 2);

  // ---------------------------------------------------------------- stage 1
  unp_t ua, ub, uc;
  logic isadd, ismul, negp, negc;
  // Nobody looks at the result unless this is one of the seven operations of the unit: three bits tell them apart, and the
  // operands do not wait for the others.
  function automatic logic is(input fpop_e k);
    return op[2:0] == k[2:0];
  endfunction
  always_comb begin
    ua = unpack(a, {1'b0, FMT});
    ub = unpack(b, {1'b0, FMT});
    uc = unpack(c, {1'b0, FMT});
    isadd = is(FP_ADD) | is(FP_SUB);
    ismul = is(FP_MUL);
    negp = is(FP_NMSUB) | is(FP_NMADD);
    negc = is(FP_SUB) | is(FP_MSUB) | is(FP_NMADD);
    if (isadd) begin  // a * 1.0 + b
      uc   = ub;
      ub   = '0;
      ub.e = 11'(BIAS);
    end
    if (ismul) begin  // a * b + (+-0)
      uc = '0;
      uc.zero = 1'b1;
      uc.s = ua.s ^ ub.s;
    end
  end
  logic s1_ps, s1_sub;
  logic [P-1:0] ma, mb, mc;
  logic signed [EW-1:0] ea, eb, ec, ep, ed, et;
  logic [SHW-1:0] sha;
  logic           sp_v;
  res_t           sp;
  always_comb begin
    ma = {(ua.e != '0), ua.m[51-:MAN]};
    mb = {(ub.e != '0), ub.m[51-:MAN]};
    mc = {(uc.e != '0), uc.m[51-:MAN]};
    ea = EW'({1'b0, ua.e[EXP-1:0]}) + EW'(ua.sub);
    eb = EW'({1'b0, ub.e[EXP-1:0]}) + EW'(ub.sub);
    ec = EW'({1'b0, uc.e[EXP-1:0]}) + EW'(uc.sub | uc.zero);
    ep = (ua.zero | ub.zero) ? (EW'(2) - EW'(BIAS)) : (ea + eb - EW'(BIAS));
    ed = ec - ep;
    et = (ed > 0) ? ec : ep;
    if (ed <= -$signed(EW'(2 * P + 1))) sha = SHW'(3 * P + 4);
    else if (ed <= $signed(EW'(P + 2))) sha = SHW'(EW'(P + 3) - ed);
    else sha = '0;
    s1_ps = ua.s ^ ub.s ^ negp;
    s1_sub = s1_ps ^ uc.s ^ negc;
    // special cases
    sp_v = 1'b0;
    sp = '0;
    if ((ua.inf & ub.zero) | (ua.zero & ub.inf)) begin
      sp_v = 1'b1;
      sp.v = FMT ? QNAN_D : QNAN_S;
      sp.f[4] = 1'b1;
    end else if (ua.nan | ub.nan | uc.nan) begin
      sp_v = 1'b1;
      sp.v = FMT ? QNAN_D : QNAN_S;
      sp.f[4] = ua.snan | ub.snan | uc.snan;
    end else if (ua.inf | ub.inf) begin
      sp_v = 1'b1;
      if (uc.inf & s1_sub) begin
        sp.v = FMT ? QNAN_D : QNAN_S;
        sp.f[4] = 1'b1;
      end else sp.v = inf_of({1'b0, FMT}, s1_ps);
    end else if (uc.inf) begin
      sp_v = 1'b1;
      sp.v = inf_of({1'b0, FMT}, uc.s ^ negc);
    end
  end
  // as wide as the sum: the redundant product is only exact modulo its width
  logic [SW-2:0] pps, ppc;
  lv_mul_csa #(
      .P(P),
      .W(SW - 1)
  ) u_mul (
      .a(ma),
      .b(mb),
      .s(pps),
      .c(ppc)
  );

  typedef struct packed {
    logic [SW-2:0]        pps,  ppc;
    logic [P-1:0]         mc;
    logic [SHW-1:0]       sha;
    logic signed [EW-1:0] ep,   ed,  et;
    logic                 ps,   sub;
    logic [2:0]           rm;
    logic                 sp_v;
    res_t                 sp;
  } s1_t;
  s1_t s1d, s1;
  assign s1d = {pps, ppc, mc, sha, ep, ed, et, s1_ps, s1_sub, rm, sp_v, sp};
  lv_fp_reg #(
      .W ($bits(s1_t)),
      .EN(C1)
  ) u_c1 (
      .clk,
      .d(s1d),
      .q(s1)
  );

  // ---------------------------------------------------------------- stage 2
  logic [SW-1:0] ash;
  logic [ P-1:0] ast;
  assign {ash, ast} = {s1.mc, {SW{1'b0}}} >> s1.sha;
  typedef struct packed {
    logic [SW-2:0]        pps,  ppc;
    logic [SW-1:0]        ash;
    logic                 stk;
    logic [SHW-1:0]       sha;
    logic signed [EW-1:0] ep,   ed,  et;
    logic                 ps,   sub;
    logic [2:0]           rm;
    logic                 sp_v;
    res_t                 sp;
  } s2_t;
  s2_t s2d, s2;
  assign s2d = {
    s1.pps, s1.ppc, ash, (|ast), s1.sha, s1.ep, s1.ed, s1.et, s1.ps, s1.sub, s1.rm, s1.sp_v, s1.sp
  };
  lv_fp_reg #(
      .W ($bits(s2_t)),
      .EN(C2)
  ) u_c2 (
      .clk,
      .d(s2d),
      .q(s2)
  );

  // ---------------------------------------------------------------- stage 3
  logic [SW:0] sraw;
  logic [SW-1:0] sneg, sum;
  logic cy, sgn;
  // product (two terms) plus addend: 3:2 compression, then one adder each
  logic [SW:0] pu, pv, zz, xs, xc;
  logic [SW-1:0] ns, nc, nx;
  assign pu = {s2.pps, 2'b00};
  assign pv = {s2.ppc, 2'b00};
  assign zz = {1'b0, s2.ash ^ {SW{s2.sub}}};
  assign xs = pu ^ pv ^ zz;
  assign xc = {
    (pu[SW-1:0] & pv[SW-1:0]) | (pu[SW-1:0] & zz[SW-1:0]) | (pv[SW-1:0] & zz[SW-1:0]),
    s2.sub & ~s2.stk
  };
  assign sraw = xs + xc;
  // addend - product = addend + ~pu + ~pv + 2
  assign ns = s2.ash ^ ~pu[SW-1:0] ^ ~pv[SW-1:0];
  assign nx = (s2.ash & ~pu[SW-1:0]) | (s2.ash & ~pv[SW-1:0]) | (~pu[SW-1:0] & ~pv[SW-1:0]);
  assign nc = {nx[SW-2:0], 1'b1};
  logic nl;
  assign {sneg, nl} = {ns, 1'b1} + {nc, 1'b1};
  assign cy = sraw[SW];
  assign sum = (s2.sub & ~cy) ? sneg : sraw[SW-1:0];
  assign sgn = s2.sub ? (cy == s2.ps) : s2.ps;
  typedef struct packed {
    logic [SW-1:0]        sum;
    logic                 stk,  sgn;
    logic [SHW-1:0]       sha;
    logic signed [EW-1:0] ep1,  et;   // product exponent + 1
    logic                 nrm,  sub;  // leading one may be anywhere
    logic [LW-1:0]        lth,  lim;  // positions the exponent allows for it, and the last one
    logic [2:0]           rm;
    logic                 sp_v;
    res_t                 sp;
  } s3_t;
  s3_t s3d, s3;
  // With nrm the product exponent + 1 is not negative; it is the longest shift allowed.
  logic [LW-1:0] lth, lim;
  always_comb
    for (int i = 0; i < LW; i++) begin
      lth[i] = s2.ep >= $signed(EW'(LW - 2 - i));
      lim[i] = s2.ep == $signed(EW'(LW - 2 - i));
    end
  assign s3d = {
    sum,
    s2.stk,
    sgn,
    s2.sha,
    s2.ep + EW'(1),
    s2.et,
    ((s2.ed <= 0) || (s2.sub && (s2.ed <= $signed(EW'(2))))),
    s2.sub,
    lth,
    lim,
    s2.rm,
    s2.sp_v,
    s2.sp
  };
  lv_fp_reg #(
      .W ($bits(s3_t)),
      .EN(C3)
  ) u_c3 (
      .clk,
      .d(s3d),
      .q(s3)
  );

  // ---------------------------------------------------------------- stage 4
  // nrm: normalise by P+2 + (leading zeros, or what the exponent allows).
  // P+1 is a fixed pre-shift and the last position a final 2:1 multiplexer; the bit set in
  // lim ends the count where the exponent does.  So neither an adder nor a comparison is in
  // the path from the zero count to the shifter.
  logic [$clog2(LW)-1:0] lzn;
  logic lzz_u, full;
  logic signed [EW-1:0] ne, elz;
  logic [SW:0] pre, shx, shd;
  logic [SHW-1:0] amt;
  lv_lzc #(
      .W(LW)
  ) u_lzc (
      .a(s3.sum[LW-1:0] | s3.lim),
      .n(lzn),
      .z(lzz_u)
  );
  always_comb begin
    elz  = s3.ep1 - EW'({1'b0, lzn});
    full = |(s3.sum[LW-1:0] & s3.lth);  // not limited by the exponent
    pre  = s3.nrm ? {1'b0, s3.sum} << (P + 1) : {1'b0, s3.sum};
    amt  = s3.nrm ? SHW'(lzn) : s3.sha;
    shx  = pre << amt;
    shd  = (s3.nrm & full) ? {shx[SW-1:0], 1'b0} : shx;
    ne   = ~s3.nrm ? s3.et : full ? elz : '0;
  end
  typedef struct packed {
    logic [SW:0]          shd;
    logic                 stk,  sgn;
    logic signed [EW-1:0] ne;
    logic                 zero;
    logic [2:0]           rm;
    logic                 sp_v;
    res_t                 sp;
  } s4_t;
  s4_t s4d, s4;
  logic s3_zero;
  assign s3_zero = s3.sub & (s3.sum == '0) & ~s3.stk;
  assign s4d = {shd, s3.stk, s3.sgn, ne, s3_zero, s3.rm, s3.sp_v, s3.sp};
  lv_fp_reg #(
      .W ($bits(s4_t)),
      .EN(C4)
  ) u_c4 (
      .clk,
      .d(s4d),
      .q(s4)
  );

  // ---------------------------------------------------------------- stage 5
  // The leading one is in one of three places, or the result is subnormal.  All four cases
  // are rounded in parallel, so that the choice does not delay the carry chain.
  //   0: one place too high   1: in place   2: one place too low   3: subnormal
  logic [3:0] cs;
  res_t [3:0] rc;
  res_t       rr;
  logic       fsg;
  always_comb begin
    cs    = '0;
    cs[0] = s4.shd[SW];
    cs[1] = ~s4.shd[SW] & s4.shd[SW-1];
    cs[2] = ~s4.shd[SW] & ~s4.shd[SW-1] & (s4.ne > $signed(EW'(1)));
    cs[3] = ~s4.shd[SW] & ~s4.shd[SW-1] & ~(s4.ne > $signed(EW'(1)));
    fsg   = s4.zero ? (s4.rm == 3'd2) : s4.sgn;
    for (int k = 0; k < 4; k++) begin
      logic        [SW-1:0] fs;
      logic signed [EW-1:0] fe;
      logic                 lost;
      logic        [  62:0] mag;
      fs = (k == 0) ? s4.shd[SW:1] : (k == 2) ? {s4.shd[SW-2:0], 1'b0} : s4.shd[SW-1:0];
      fe = (k == 0) ? s4.ne + EW'(1) : (k == 1) ? s4.ne : (k == 2) ? s4.ne - EW'(1) : '0;
      lost = (k == 0) & s4.shd[0];
      mag = '0;
      mag[EXP+MAN-1:0] = {fe[EXP-1:0], fs[SW-2-:MAN]};  // fs[SW-1] is the hidden bit
      rc[k] = fp_round(
        {
          1'b0, FMT
        },
        fsg,
        s4.rm,
        mag,
        fs[SW-2-MAN],
        fs[SW-3-MAN],
        (|fs[SW-4-MAN:0]) | s4.stk | lost,
        fe >= $signed(
            EW'((1 << EXP) - 1))
      );
    end
    rr = '0;
    for (int k = 0; k < 4; k++) rr |= {$bits(res_t) {cs[k] & ~s4.sp_v}} & rc[k];
    rr |= {$bits(res_t) {s4.sp_v}} & s4.sp;
  end
  // latencies beyond the internal cuts are plain delay stages
  if (LAT > 5) begin : g_dly
    res_t [LAT-6:0] rq;
    always_ff @(posedge clk) begin
      rq[0] <= rr;
      for (int i = 1; i < LAT - 5; i++) rq[i] <= rq[i-1];
    end
    assign y = rq[LAT-6].v;
    assign flags = rq[LAT-6].f;
  end else begin : g_nodly
    assign y = rr.v;
    assign flags = rr.f;
  end
endmodule
