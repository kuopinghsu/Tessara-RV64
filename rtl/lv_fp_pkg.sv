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
// lv_fp_pkg : functions shared by the floating-point units, for single, double and half precision
//
//   unpack()    splits an operand into sign, exponent and fraction (left aligned) and tells whether
//               it is zero, subnormal, infinite or a NaN.  An operand in single or half precision
//               that is not NaN-boxed counts as the canonical NaN
//   pack()      puts a result together; results in single and half precision are NaN-boxed
//   inf_of(), max_of(), qnan_of()   infinity, the largest finite number, the canonical NaN
//   exp_zero(), exp_top()           tests of the exponent
//   round_up()  the decision of the five rounding modes
//   fp_round()  rounds a result and sets the flags for overflow, underflow and inexact
//
// Rounding follows IEEE 754; tininess is detected after rounding, as RISC-V requires.  A result is
// a res_t: the value and the flags {NV, DZ, OF, UF, NX}.  fmt is the number of the format in the
// instructions: 0 for single, 1 for double and 2 for half precision.  Only the conversions use half
// precision.  The other units give a constant for the upper bit, so nothing of it is left in them.
// ============================================================================
package lv_fp_pkg;
  localparam logic [1:0] FP_S = 2'd0, FP_D = 2'd1, FP_H = 2'd2;

  typedef struct packed {
    logic        s;
    logic [10:0] e;                          // biased exponent as stored
    logic [51:0] m;                          // fraction, left aligned
    logic        zero, sub, inf, nan, snan;
  } unp_t;

  function automatic unp_t unpack(input logic [63:0] x, input logic [1:0] fmt);
    unp_t u;
    logic box, top;
    logic [31:0] w;
    logic [15:0] h;
    box = &x[63:32];
    w   = box ? x[31:0] : 32'h7fc0_0000;
    h   = (box & (&x[31:16])) ? x[15:0] : 16'h7e00;
    if (fmt[1]) begin
      u.s = h[15];
      u.e = {6'b0, h[14:10]};
      u.m = {h[9:0], 42'd0};
    end else if (fmt[0]) begin
      u.s = x[63];
      u.e = x[62:52];
      u.m = x[51:0];
    end else begin
      u.s = w[31];
      u.e = {3'b0, w[30:23]};
      u.m = {w[22:0], 29'd0};
    end
    top    = u.e == (fmt[1] ? 11'h01f : fmt[0] ? 11'h7ff : 11'h0ff);
    u.zero = (u.e == '0) & (u.m == '0);
    u.sub  = (u.e == '0) & (u.m != '0);
    u.inf  = top & (u.m == '0);
    u.nan  = top & (u.m != '0);
    u.snan = u.nan & ~u.m[51];
    return u;
  endfunction

  localparam logic [63:0] QNAN_D = 64'h7ff8_0000_0000_0000;
  localparam logic [63:0] QNAN_S = 64'hffff_ffff_7fc0_0000;
  localparam logic [63:0] QNAN_H = 64'hffff_ffff_ffff_7e00;
  function automatic logic [63:0] qnan_of(input logic [1:0] fmt);
    return fmt[1] ? QNAN_H : fmt[0] ? QNAN_D : QNAN_S;
  endfunction

  function automatic logic [63:0] pack(input logic [1:0] fmt, input logic s,
                                       input logic [62:0] mag);
    return fmt[1] ? {48'hffff_ffff_ffff, s, mag[14:0]} :
           fmt[0] ? {s, mag} : {32'hffff_ffff, s, mag[30:0]};
  endfunction
  function automatic logic [63:0] inf_of(input logic [1:0] fmt, input logic s);
    return pack(fmt, s, fmt[1] ? 63'h7c00 : fmt[0] ? 63'h7ff0_0000_0000_0000 : 63'h7f80_0000);
  endfunction
  function automatic logic [63:0] max_of(input logic [1:0] fmt, input logic s);
    return pack(fmt, s, fmt[1] ? 63'h7bff : fmt[0] ? 63'h7fef_ffff_ffff_ffff : 63'h7f7f_ffff);
  endfunction
  // the exponent of a magnitude: is it zero, are all of its bits set?
  function automatic logic exp_zero(input logic [1:0] fmt, input logic [62:0] mag);
    return fmt[1] ? (mag[14:10] == '0) : fmt[0] ? (mag[62:52] == '0) : (mag[30:23] == '0);
  endfunction
  function automatic logic exp_top(input logic [1:0] fmt, input logic [62:0] mag);
    return fmt[1] ? (&mag[14:10]) : fmt[0] ? (&mag[62:52]) : (&mag[30:23]);
  endfunction

  function automatic logic round_up(input logic [2:0] rm, input logic s, input logic lsb,
                                    input logic r, input logic st);
    case (rm)
      3'd0:    return r & (st | lsb);
      3'd1:    return 1'b0;
      3'd2:    return s & (r | st);
      3'd3:    return ~s & (r | st);
      default: return r;
    endcase
  endfunction

  typedef struct packed {
    logic [63:0] v;
    logic [4:0]  f;
  } res_t;

  // mag = {biased exponent, fraction} before rounding, right aligned.
  // r/st: round and sticky bit;  r2/st2: the same one position further down
  // (used only to decide whether a subnormal result is tiny).
  function automatic res_t fp_round(input logic [1:0] fmt, input logic s, input logic [2:0] rm,
                                    input logic [62:0] mag, input logic r, input logic r2,
                                    input logic st2, input logic ovf);
    res_t o;
    logic st, up, exp0, exp0r, of, nx, tiny, tomax;
    logic [62:0] rr;
    st    = r2 | st2;
    up    = round_up(rm, s, mag[0], r, st);
    rr    = up ? mag + 63'd1 : mag;  // both ready before the sticky bit
    exp0  = exp_zero(fmt, mag);
    exp0r = exp_zero(fmt, rr);
    of    = ovf | exp_top(fmt, rr);
    nx    = r | st | of;
    tiny  = exp0r | (exp0 & ~(r & round_up(rm, s, 1'b1, r2, st2)));
    tomax = (rm == 3'd1) | (rm == 3'd2 & ~s) | (rm == 3'd3 & s);
    if (of) o.v = tomax ? max_of(fmt, s) : inf_of(fmt, s);
    else o.v = pack(fmt, s, rr);
    o.f = {1'b0, 1'b0, of, tiny & nx & ~of, nx};
    return o;
  endfunction
endpackage
