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
//   lv_fp_conv    conversions between integers and both formats, and from one format to the other:
//                 normalise, shift, round.  LAT = 2..8 cycles
//   lv_fp_simple  comparisons, minimum and maximum, sign injection, classification, moves between
//                 the register files.  LAT = 2..8 cycles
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
  logic f2i, i2f, sfmt, s;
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
  // four bits tell the nine operations of this unit apart, see lv_fp_fma
  function automatic logic is(input fpop_e k);
    return op[3:0] == k[3:0];
  endfunction
  always_comb begin
    f2i  = is(FP_F2W) | is(FP_F2WU) | is(FP_F2L) | is(FP_F2LU);
    i2f  = is(FP_W2F) | is(FP_WU2F) | is(FP_L2F) | is(FP_LU2F);
    is32 = is(FP_F2W) | is(FP_F2WU) | is(FP_W2F) | is(FP_WU2F);
    uns  = is(FP_F2WU) | is(FP_F2LU) | is(FP_WU2F) | is(FP_LU2F);
    sfmt = f2i ? fmt : ~fmt;  // FCVT.S.D / FCVT.D.S: source is the other format
    u    = unpack(a, sfmt);
    x    = '0;
    if (i2f) begin
      x   = is32 ? (uns ? {32'd0, ia[31:0]} : {{32{ia[31]}}, ia[31:0]}) : ia;
      s   = ~uns & x[63];
      mag = s ? -x : x;
    end else begin
      s   = u.s;
      mag = {(u.e != '0), u.m, 11'd0};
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
    logic [2:0]         rm;
    logic               sp_v;
    res_t               sp;
  } s1_t;
  s1_t d1, q1;
  assign d1 = {sig, lz, e, s, f2i, is32, uns, fmt, zero, u.nan, u.inf, rm, sp_v, sp};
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
  typedef struct packed {
    logic [66:0]        sr;
    logic               st;
    logic signed [12:0] e;
    logic               s,    f2i, is32, uns, fmt, nan, inf, big, sub;
    logic [2:0]         rm;
    logic               sp_v;
    res_t               sp;
  } s2_t;
  s2_t d2, q2;
  assign d2 = {
    sr,
    st,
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
    if (q2.f2i) begin
      up  = round_up(q2.rm, q2.s, q2.sr[3], q2.sr[2], (|q2.sr[1:0]) | q2.st);
      iv  = {1'b0, q2.sr[66:3]} + 65'(up);
      neg = q2.s & ~q2.nan;
      if (q2.uns) bad = neg ? (iv != '0) : (q2.is32 ? (|iv[64:32]) : iv[64]);
      else
        bad = neg ? (q2.is32 ? (iv > 65'h8000_0000) : (iv > {2'b01, 63'd0}))
                            : (q2.is32 ? (|iv[64:31]) : (|iv[64:63]));
      bad = bad | q2.nan | q2.inf | q2.big;
      res = neg ? ~q2.sr[66:3] + {63'd0, ~up} : iv[63:0];  // -(x + up) = ~x + ~up
      if (bad) begin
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
    input  logic [63:0] a,
    b,
    ia,
    output logic [63:0] y,
    output logic [ 4:0] flags
);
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
      FP_LE: begin
        r.v = {63'd0, ~anynan & (lt | eq)};
        r.f[4] = anynan;
      end
      FP_LT: begin
        r.v = {63'd0, ~anynan & lt & ~eq};
        r.f[4] = anynan;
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
      default: r.v = fmt ? ia : {32'hffff_ffff, ia[31:0]};  // FP_MVFX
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
