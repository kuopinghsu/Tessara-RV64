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
// lv_fp_pkg : functions shared by the floating-point units, for single and double precision
//
//   unpack()    splits an operand into sign, exponent and fraction (left aligned) and tells whether
//               it is zero, subnormal, infinite or a NaN.  A single-precision operand that is not
//               NaN-boxed counts as the canonical NaN
//   pack()      puts a result together; single-precision results are NaN-boxed
//   inf_of()    infinity
//   round_up()  the decision of the five rounding modes
//   fp_round()  rounds a result and sets the flags for overflow, underflow and inexact
//
// Rounding follows IEEE 754; tininess is detected after rounding, as RISC-V requires.  A result is
// a res_t: the value and the flags {NV, DZ, OF, UF, NX}.  fmt is 0 for single and 1 for double
// precision.
// ============================================================================
package lv_fp_pkg;
  typedef struct packed {
    logic        s;
    logic [10:0] e;                          // biased exponent as stored
    logic [51:0] m;                          // fraction, left aligned
    logic        zero, sub, inf, nan, snan;
  } unp_t;

  function automatic unp_t unpack(input logic [63:0] x, input logic fmt);
    unp_t u;
    logic box;
    logic [31:0] w;
    box = &x[63:32];
    w   = box ? x[31:0] : 32'h7fc0_0000;
    if (fmt) begin
      u.s = x[63];
      u.e = x[62:52];
      u.m = x[51:0];
    end else begin
      u.s = w[31];
      u.e = {3'b0, w[30:23]};
      u.m = {w[22:0], 29'd0};
    end
    u.zero = (u.e == '0) & (u.m == '0);
    u.sub  = (u.e == '0) & (u.m != '0);
    u.inf  = (u.e == (fmt ? 11'h7ff : 11'h0ff)) & (u.m == '0);
    u.nan  = (u.e == (fmt ? 11'h7ff : 11'h0ff)) & (u.m != '0);
    u.snan = u.nan & ~u.m[51];
    return u;
  endfunction

  localparam logic [63:0] QNAN_D = 64'h7ff8_0000_0000_0000;
  localparam logic [63:0] QNAN_S = 64'hffff_ffff_7fc0_0000;

  function automatic logic [63:0] pack(input logic fmt, input logic s, input logic [62:0] mag);
    return fmt ? {s, mag} : {32'hffff_ffff, s, mag[30:0]};
  endfunction
  function automatic logic [63:0] inf_of(input logic fmt, input logic s);
    return fmt ? {s, 11'h7ff, 52'd0} : {32'hffff_ffff, s, 8'hff, 23'd0};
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
  function automatic res_t fp_round(input logic fmt, input logic s, input logic [2:0] rm,
                                    input logic [62:0] mag, input logic r, input logic r2,
                                    input logic st2, input logic ovf);
    res_t o;
    logic st, up, exp0, exp0r, of, nx, tiny, tomax;
    logic [62:0] rr;
    st    = r2 | st2;
    up    = round_up(rm, s, mag[0], r, st);
    rr    = up ? mag + 63'd1 : mag;  // both ready before the sticky bit
    exp0  = fmt ? (mag[62:52] == '0) : (mag[30:23] == '0);
    exp0r = fmt ? (rr[62:52] == '0) : (rr[30:23] == '0);
    of    = ovf | (fmt ? (&rr[62:52]) : (&rr[30:23]));
    nx    = r | st | of;
    tiny  = exp0r | (exp0 & ~(r & round_up(rm, s, 1'b1, r2, st2)));
    tomax = (rm == 3'd1) | (rm == 3'd2 & ~s) | (rm == 3'd3 & s);
    if (of)
      o.v = tomax ? (fmt ? {s, 63'h7fef_ffff_ffff_ffff} : {32'hffff_ffff, s, 31'h7f7f_ffff}) : inf_of(
          fmt, s
      );
    else o.v = pack(fmt, s, rr);
    o.f = {1'b0, 1'b0, of, tiny & nx & ~of, nx};
    return o;
  endfunction
endpackage
