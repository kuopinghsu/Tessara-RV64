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
// lv_fp_misc.sv : floating-point operations other than arithmetic, fully pipelined
//
//   lv_fp_conv    conversions between integers and both formats, and from one format to the other,
//                 and rounding to integral values (Zfa): normalise, shift, round.  LAT = 2..8
//                 cycles
//   lv_fp_simple  comparisons, minimum and maximum, sign injection, classification, moves between
//                 the register files, and constants (Zfa).  LAT = 2..8 cycles
//
// Both take single and double precision; fmt is 1 for double.
// ============================================================================
module lv_fp_conv
  import lv_pkg::*;
  import lv_fp_pkg::*;
#(
    parameter int unsigned LAT = 3
) (
    input  logic        clk,
    input  logic [ 5:0] op,
    input  logic        fmt,   // destination format (source for F2I)
    input  logic [ 2:0] rm,
    input  logic [63:0] a,
    ia,
    output logic [63:0] y,
    output logic [ 4:0] flags
);
  localparam bit C1 = (LAT >= 3);
  localparam bit C2 = (LAT >= 2);
  // ------------------------------------------ stage 1: unpack and normalise
  logic f2i, i2f, rnd, mod, hi, sfmt, s;
  unp_t u;
  logic [63:0] mag, sig, x;
  logic [6:0] lz;
  logic signed [12:0] e;
  logic zero, sp_v;
  res_t sp;
  logic is32, uns;
  logic [5:0] lzn;
  logic       lzz;
  lv_lzc #(
      .W(64)
  ) u_lzc (
      .a(mag),
      .n(lzn),
      .z(lzz)
  );
  // four bits tell the twelve operations of this unit apart, see lv_fp_fma
  function automatic logic is(input fpop_e k);
    return op[3:0] == k[3:0];
  endfunction
  always_comb begin
    rnd  = is(FP_RND) | is(FP_RNDX);
    mod  = is(FP_F2MOD);
    f2i  = is(FP_F2W) | is(FP_F2WU) | is(FP_F2L) | is(FP_F2LU) | mod;
    i2f  = is(FP_W2F) | is(FP_WU2F) | is(FP_L2F) | is(FP_LU2F);
    is32 = is(FP_F2W) | is(FP_F2WU) | is(FP_W2F) | is(FP_WU2F) | mod;
    uns  = is(FP_F2WU) | is(FP_F2LU) | is(FP_WU2F) | is(FP_LU2F);
    sfmt = fmt ^ is(FP_F2F);  // FCVT.S.D / FCVT.D.S: source is the other format
    u    = unpack(a, sfmt);
    // FCVTMOD, 2**64 and above: all but the lowest 20 bits have weights that are multiples of 2**32
    hi   = mod & a[62] & ((|a[61:58]) | (&a[57:52]));
    // bits 1:0 of the operation: 64 bits, unsigned.  The way through the negation is long, so x does not wait for i2f
    x    = op[1] ? ia : {{32{~op[0] & ia[31]}}, ia[31:0]};
    if (i2f) begin
      s   = ~op[0] & x[63];
      mag = s ? -x : x;
    end else begin
      s   = u.s;
      mag = {(u.e != '0), u.m, 11'd0} & {{33{~hi}}, {31{1'b1}}};
    end
  end
  always_comb begin
    lz   = lzz ? 7'd64 : {1'b0, lzn};
    zero = lzz;
    sig  = mag << {lz[5:3], 3'b0};  // the rest in stage 2
    // the exponent is e - lz; the zero count is late and subtracted in stage 2
    if (i2f) e = 13'sd63;
    else e = $signed({2'b0, u.e}) + $signed({12'd0, u.sub}) - (sfmt ? 13'sd1023 : 13'sd127);
    sp_v = 1'b0;
    sp   = '0;
    if (!i2f && !f2i) begin
      if (u.nan) begin
        sp_v = 1'b1;
        sp.v = fmt ? QNAN_D : QNAN_S;
        sp.f[4] = u.snan;
      end else if (u.inf) begin
        sp_v = 1'b1;
        sp.v = inf_of(fmt, s);
      end
    end
    if (!f2i && zero && !sp_v) begin
      sp_v = 1'b1;
      sp.v = pack(fmt, s, '0);
    end
  end
  typedef struct packed {
    logic [63:0]        sig;
    logic [6:0]         lz;
    logic signed [12:0] e;
    logic               s,    f2i, is32, uns, fmt, zero, nan, inf;
    logic               rnd,  rnx, mod;
    logic [2:0]         rm;
    logic               sp_v;
    res_t               sp;
  } s1_t;
  s1_t d1, q1;
  assign d1 = {
    sig, lz, e, s, f2i, is32, uns, fmt, zero, u.nan, u.inf | hi, rnd, is(FP_RNDX), mod, rm, sp_v, sp
  };
  lv_fp_reg #(
      .W ($bits(s1_t)),
      .EN(C1)
  ) u_c1 (
      .clk,
      .d(d1),
      .q(q1)
  );

  // ------------------------------------------ stage 2: right shift, sticky
  logic [66:0] sx, sr;
  logic st, big;
  logic signed [12:0] n, e2;
  logic [6:0] sh;
  always_comb begin
    logic [66:0] m;
    n   = (q1.f2i ? 13'sd63 : q1.fmt ? -13'sd1022 : -13'sd126) - q1.e + $signed({6'd0, q1.lz});
    e2  = q1.e - $signed({6'd0, q1.lz});
    big = q1.f2i & n[12];
    if (n < 0) sh = 7'd0;
    else if (n > 13'sd66) sh = 7'd67;
    else sh = n[6:0];
    sx = {q1.sig << q1.lz[2:0], 3'b0};
    sr = sx >> sh;
    m  = ~({67{1'b1}} << sh);
    st = |(sx & m);
    if (q1.zero) begin
      sr = '0;
      st = 1'b0;
    end
  end
  // Rounding to an integral value keeps the format: {exponent, fraction} is cut at the position of the ones.  To round up, all
  // bits behind it are set, and the adder of stage 3 adds one at the end.
  logic rup, rin;  // round up, inexact
  logic [62:0] rv;
  always_comb begin
    logic [51:0] f, k;  // k: the bits behind the ones
    logic [52:0] one;  // the lowest bit that stays
    logic [12:0] em;
    logic g, t, lo, neg1;
    f    = q1.sig[62:11];
    em   = q1.e - 13'sd1;  // biased exponent, but for the highest bit
    lo   = q1.e[12];  // below 1
    neg1 = &q1.e;  // from 0.5 to 1
    k    = (|q1.e[11:6]) ? '0 : {52{1'b1}} >> q1.e[5:0];
    one  = {k, 1'b1} & ~{1'b0, k} & {1'b1, f};
    if (lo) begin
      g   = neg1;
      t   = ~neg1 | (|f);
      rup = round_up(q1.rm, q1.s, 1'b0, g, t);
      rv  = q1.fmt ? {11'h3fe, {52{1'b1}}} : {11'h07e, {52{1'b1}}};
      if (!rup) rv = '0;
    end else begin
      g   = |(f & k & ~{1'b0, k[51:1]});
      t   = |(f & (k >> 1));
      rup = round_up(q1.rm, q1.s, |one, g, t);
      rv  = {q1.fmt ? {~em[10], em[9:0]} : {3'b0, ~em[7], em[6:0]}, rup ? f | k : f & ~k};
    end
    rin = g | t;
  end
  typedef struct packed {
    logic [66:0]        sr;
    logic               st;
    logic signed [12:0] e;
    logic               s,    f2i, is32, uns, fmt, nan, inf, big, sub;
    logic               rnd,  rup, mod;
    logic [2:0]         rm;
    logic               sp_v;
    res_t               sp;
  } s2_t;
  s2_t d2, q2;
  assign d2 = {
    q1.rnd ? {1'b0, rv, 3'b0} : sr,
    q1.rnd ? q1.rnx & rin : st,
    e2,
    q1.s,
    q1.f2i,
    q1.is32,
    q1.uns,
    q1.fmt,
    q1.nan,
    q1.inf,
    big,
    (n > 0),
    q1.rnd,
    rup,
    q1.mod,
    q1.rm,
    q1.sp_v,
    q1.sp
  };
  lv_fp_reg #(
      .W ($bits(s2_t)),
      .EN(C2)
  ) u_c2 (
      .clk,
      .d(d2),
      .q(q2)
  );

  // ------------------------------------------ stage 3: rounding
  res_t r;
  always_comb begin
    logic [64:0] iv;
    logic up, bad, neg;
    logic [63:0] res;
    logic [62:0] mg;
    logic [12:0] be;
    iv  = '0;
    up  = 1'b0;
    bad = 1'b0;
    neg = 1'b0;
    res = '0;
    mg  = '0;
    be  = '0;
    up  = q2.rnd ? q2.rup : round_up(q2.rm, q2.s, q2.sr[3], q2.sr[2], (|q2.sr[1:0]) | q2.st);
    iv  = {1'b0, q2.sr[66:3]} + 65'(up);
    if (q2.rnd) begin
      r.v = q2.fmt ? {q2.s, iv[62:0]} : {32'hffff_ffff, q2.s, iv[59:29]};
      r.f = {4'd0, q2.st};
      if (q2.sp_v) r = q2.sp;
    end else if (q2.f2i) begin
      neg = q2.s & ~q2.nan;
      if (q2.uns) bad = neg ? (iv != '0) : (q2.is32 ? (|iv[64:32]) : iv[64]);
      else
        bad = neg ? (q2.is32 ? (iv > 65'h8000_0000) : (iv > {2'b01, 63'd0}))
                            : (q2.is32 ? (|iv[64:31]) : (|iv[64:63]));
      bad = bad | q2.nan | q2.inf | q2.big;
      res = neg ? ~q2.sr[66:3] + {63'd0, ~up} : iv[63:0];  // -(x + up) = ~x + ~up
      if (q2.mod) res = res & {64{~q2.big}};
      else if (bad) begin
        if (q2.uns) res = neg ? '0 : '1;
        else if (q2.is32) res = neg ? 64'hffff_ffff_8000_0000 : 64'h0000_0000_7fff_ffff;
        else res = neg ? {1'b1, 63'd0} : {1'b0, {63{1'b1}}};
      end
      if (q2.is32) res = {{32{res[31]}}, res[31:0]};
      r.v = res;
      r.f = {bad, 3'b0, ~bad & (q2.sr[2] | (|q2.sr[1:0]) | q2.st)};
    end else begin
      be = q2.sub ? 13'd0 : (q2.e + (q2.fmt ? 13'sd1023 : 13'sd127));
      if (q2.fmt) begin
        mg = {be[10:0], q2.sr[65:14]};
        r = fp_round(
          1'b1,
          q2.s,
          q2.rm,
          mg,
          q2.sr[13],
          q2.sr[12],
          (|q2.sr[11:0]) | q2.st,
          ($signed(
              be) >= 13'sd2047)
        );
      end else begin
        mg = {32'd0, be[7:0], q2.sr[65:43]};
        r = fp_round(
          1'b0,
          q2.s,
          q2.rm,
          mg,
          q2.sr[42],
          q2.sr[41],
          (|q2.sr[40:0]) | q2.st,
          ($signed(
              be) >= 13'sd255)
        );
      end
      if (q2.sp_v) r = q2.sp;
    end
  end
  // latencies beyond the internal cuts are plain delay stages
  if (LAT > 3) begin : g_dly
    res_t [LAT-4:0] rq;
    always_ff @(posedge clk) begin
      rq[0] <= r;
      for (int i = 1; i < LAT - 3; i++) rq[i] <= rq[i-1];
    end
    assign y = rq[LAT-4].v;
    assign flags = rq[LAT-4].f;
  end else begin : g_nodly
    assign y = r.v;
    assign flags = r.f;
  end
endmodule

module lv_fp_simple
  import lv_pkg::*;
  import lv_fp_pkg::*;
#(
    parameter int unsigned LAT = 2
) (
    input  logic        clk,
    input  logic [ 5:0] op,
    input  logic        fmt,
    input  logic [ 2:0] rm,    // for FP_LI: see lv_pkg
    input  logic [63:0] a,
    b,
    ia,
    output logic [63:0] y,
    output logic [ 4:0] flags
);
  // the constants of FLI: exponent and the first two bits of the fraction
  function automatic logic [63:0] fli(input logic dbl, input logic [4:0] n);
    logic [10:0] e;  // without bias
    logic [ 1:0] m;
    m = 2'b00;
    case (n)
      5'd2:  e = -11'd16;
      5'd3:  e = -11'd15;
      5'd4:  e = -11'd8;
      5'd5:  e = -11'd7;
      5'd6:  e = -11'd4;
      5'd7:  e = -11'd3;
      5'd23: e = 11'd2;
      5'd24: e = 11'd3;
      5'd25: e = 11'd4;
      5'd26: e = 11'd7;
      5'd27: e = 11'd8;
      5'd28: e = 11'd15;
      5'd29: e = 11'd16;
      default: begin  // 8 to 22: 0.25 to 3 in steps of a quarter of the power of two; 0: -1
        e = (n == 5'd0) ? 11'd0 : {{9{~n[4]}}, n[3:2]};
        m = (n[4:1] == 4'd0) ? 2'd0 : n[1:0];
      end
    endcase
    e = dbl ? {~e[10], e[9:0]} - 11'd1 : {3'b0, ~e[7], e[6:0]} - 11'd1;
    if (n == 5'd1) e = 11'd1;  // the smallest normal number
    if (n[4:1] == 4'hf) begin  // infinity, NaN
      e = dbl ? 11'h7ff : 11'h0ff;
      m = {n[0], 1'b0};
    end
    return dbl ? {n == 5'd0, e, m, 50'd0} : {32'hffff_ffff, n == 5'd0, e[7:0], m, 21'd0};
  endfunction

  unp_t ua, ub;
  logic [63:0] ra, rb;  // canonical operands
  logic lt, eq, anynan, asnan;
  res_t r;
  always_comb begin
    logic sel;
    ua = unpack(a, fmt);
    ub = unpack(b, fmt);
    ra = (fmt | (&a[63:32])) ? a : QNAN_S;
    rb = (fmt | (&b[63:32])) ? b : QNAN_S;
    anynan = ua.nan | ub.nan;
    asnan = ua.snan | ub.snan;
    eq = ((ua.zero & ub.zero) | ({ua.s, ua.e, ua.m} == {ub.s, ub.e, ub.m}));
    if (ua.s != ub.s) lt = ua.s & ~(ua.zero & ub.zero);
    else lt = ua.s ? ({ua.e, ua.m} > {ub.e, ub.m}) : ({ua.e, ua.m} < {ub.e, ub.m});
    r   = '0;
    sel = 1'b0;
    case (op)
      FP_SGNJ, FP_SGNJN, FP_SGNJX: begin
        sel = (op == FP_SGNJ) ? ub.s : (op == FP_SGNJN) ? ~ub.s : (ua.s ^ ub.s);
        r.v = fmt ? {sel, ra[62:0]} : {32'hffff_ffff, sel, ra[30:0]};
      end
      FP_MIN, FP_MAX: begin
        r.f[4] = asnan;
        // -0 orders below +0
        sel = lt | (ua.zero & ub.zero & ua.s & ~ub.s);
        if (op == FP_MAX) sel = ~sel;
        if (ua.nan & ub.nan) r.v = fmt ? QNAN_D : QNAN_S;
        else if (ua.nan) r.v = rb;
        else if (ub.nan) r.v = ra;
        else r.v = sel ? ra : rb;
      end
      FP_MINM, FP_MAXM: begin
        r.f[4] = asnan;
        sel = lt | (ua.zero & ub.zero & ua.s & ~ub.s);
        if (op == FP_MAXM) sel = ~sel;
        r.v = anynan ? (fmt ? QNAN_D : QNAN_S) : sel ? ra : rb;
      end
      FP_LE, FP_LEQ: begin
        r.v = {63'd0, ~anynan & (lt | eq)};
        r.f[4] = (op == FP_LE) ? anynan : asnan;
      end
      FP_LT, FP_LTQ: begin
        r.v = {63'd0, ~anynan & lt & ~eq};
        r.f[4] = (op == FP_LT) ? anynan : asnan;
      end
      FP_EQ: begin
        r.v = {63'd0, ~anynan & eq};
        r.f[4] = asnan;
      end
      FP_CLASS: begin
        r.v[0] = ua.s & ua.inf;
        r.v[1] = ua.s & ~ua.inf & ~ua.nan & ~ua.sub & ~ua.zero;
        r.v[2] = ua.s & ua.sub;
        r.v[3] = ua.s & ua.zero;
        r.v[4] = ~ua.s & ua.zero;
        r.v[5] = ~ua.s & ua.sub;
        r.v[6] = ~ua.s & ~ua.inf & ~ua.nan & ~ua.sub & ~ua.zero;
        r.v[7] = ~ua.s & ua.inf;
        r.v[8] = ua.snan;
        r.v[9] = ua.nan & ~ua.snan;
      end
      FP_MVXF: r.v = fmt ? a : {{32{a[31]}}, a[31:0]};
      FP_MVFX: r.v = fmt ? ia : {32'hffff_ffff, ia[31:0]};
      default: r.v = fli(fmt, {op[1:0], rm});
    endcase
  end
  if (LAT < 2) begin : g_comb
    assign y = r.v;
    assign flags = r.f;
  end else begin : g_dly
    res_t [LAT-2:0] rq;
    always_ff @(posedge clk) begin
      rq[0] <= r;
      for (int i = 1; i < LAT - 1; i++) rq[i] <= rq[i-1];
    end
    assign y = rq[LAT-2].v;
    assign flags = rq[LAT-2].f;
  end
endmodule
