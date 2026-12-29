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
// lv_fp_divsqrt : iterative divide (radix-4, 2 bits/cycle) and square root (1 bit/cycle)
//
// One operation at a time, in single or double precision: start takes the operands, done stays high
// with the result until take, and kill ends the operation at once.  The operands are normalised
// first, the quotient or root is calculated with a remainder that gives the sticky bit, and the
// result is rounded.  Zeros, infinities and NaNs need no iterations.
//
// Single precision finishes in about half the cycles of double precision.
// ============================================================================
module lv_fp_divsqrt
  import lv_pkg::*;
  import lv_fp_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic        kill,
    input  logic        issqrt,
    input  logic        fmt,
    input  logic [ 2:0] rm,
    input  logic [63:0] a,
    b,
    output logic        done,
    input  logic        take,
    output logic [63:0] y,
    output logic [ 4:0] flags
);
  typedef enum logic [2:0] {
    F_IDLE,
    F_NORM,
    F_SETUP,
    F_RUN,
    F_SHIFT,
    F_ROUND,
    F_DONE
  } st_e;
  st_e st;
  unp_t ua, ub, qa, qb;
  logic sq, f, s;
  logic [2:0] r_m;
  assign ua = unpack(a, {1'b0, fmt});
  assign ub = unpack(b, {1'b0, fmt});

  logic [52:0] ma, mb;
  logic signed [12:0] ea, eb, e;
  logic [5:0] lza, lzb;
  always_comb begin
    lza = '0;
    lzb = '0;
    for (int i = 0; i < 53; i++) begin
      if (ma[i]) lza = 6'(52 - i);
      if (mb[i]) lzb = 6'(52 - i);
    end
  end

  logic [56:0] rem;  // partial remainder
  logic [54:0] root;
  logic [54:0] d;
  logic [56:0] d3;
  logic [57:0] rad;
  logic [55:0] q;
  logic [ 5:0] n;
  logic [56:0] r4, t1, t2, t3, srem, strial, sdiff;
  assign r4 = {rem[54:0], 2'b00};
  assign t1 = r4 - {2'b0, d};
  assign t2 = r4 - {1'b0, d, 1'b0};
  assign t3 = r4 - d3;
  assign srem = {rem[54:0], rad[57:56]};
  assign strial = {root[54:0], 2'b01};
  assign sdiff = srem - strial;

  res_t        res;
  logic [66:0] sr;
  logic        stk;
  logic signed [12:0] emin, nsh;
  assign emin = f ? -13'sd1022 : -13'sd126;
  assign nsh = emin - e;
  assign done = (st == F_DONE);
  assign y = res.v;
  assign flags = res.f;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= F_IDLE;
      res <= '0;
      sq <= 0;
      f <= 0;
      s <= 0;
      r_m <= '0;
      qa <= '0;
      qb <= '0;
      ma <= '0;
      mb <= '0;
      ea <= '0;
      eb <= '0;
      e <= '0;
      rem <= '0;
      root <= '0;
      d <= '0;
      d3 <= '0;
      rad <= '0;
      q <= '0;
      n <= '0;
      sr <= '0;
      stk <= 0;
    end else if (kill) st <= F_IDLE;
    else
      case (st)
        F_IDLE:
        if (start) begin
          st  <= F_NORM;
          sq  <= issqrt;
          f   <= fmt;
          r_m <= rm;
          qa  <= ua;
          qb  <= ub;
          s   <= issqrt ? ua.s : (ua.s ^ ub.s);
          ma  <= {(ua.e != '0), ua.m};
          mb  <= {(ub.e != '0), ub.m};
          ea  <= $signed({2'b0, ua.e}) + $signed({12'd0, ua.sub}) - (fmt ? 13'sd1023 : 13'sd127);
          eb  <= $signed({2'b0, ub.e}) + $signed({12'd0, ub.sub}) - (fmt ? 13'sd1023 : 13'sd127);
        end
        F_NORM: begin
          ma  <= ma << lza;
          ea  <= ea - $signed({7'd0, lza});
          mb  <= mb << lzb;
          eb  <= eb - $signed({7'd0, lzb});
          st  <= F_SETUP;
          res <= '0;
          if (sq) begin
            if (qa.nan) begin
              res.v <= f ? QNAN_D : QNAN_S;
              res.f[4] <= qa.snan;
              st <= F_DONE;
            end else if (qa.zero) begin
              res.v <= pack({1'b0, f}, s, '0);
              st <= F_DONE;
            end else if (qa.s) begin
              res.v <= f ? QNAN_D : QNAN_S;
              res.f[4] <= 1'b1;
              st <= F_DONE;
            end else if (qa.inf) begin
              res.v <= inf_of({1'b0, f}, 1'b0);
              st <= F_DONE;
            end
          end else begin
            if (qa.nan | qb.nan) begin
              res.v <= f ? QNAN_D : QNAN_S;
              res.f[4] <= qa.snan | qb.snan;
              st <= F_DONE;
            end else if ((qa.inf & qb.inf) | (qa.zero & qb.zero)) begin
              res.v <= f ? QNAN_D : QNAN_S;
              res.f[4] <= 1'b1;
              st <= F_DONE;
            end else if (qa.inf | qb.zero) begin
              res.v <= inf_of({1'b0, f}, s);
              res.f[3] <= ~qa.inf;
              st <= F_DONE;
            end else if (qa.zero | qb.inf) begin
              res.v <= pack({1'b0, f}, s, '0);
              st <= F_DONE;
            end
          end
        end
        F_SETUP: begin
          st <= F_RUN;
          if (sq) begin
            e    <= (ea - $signed({12'd0, ea[0]})) >>> 1;
            rad  <= ea[0] ? {ma, 5'd0} : {1'b0, ma, 4'd0};
            rem  <= '0;
            root <= '0;
            n    <= f ? 6'd55 : 6'd26;
          end else begin
            e   <= ea - eb - ((ma < mb) ? 13'sd1 : 13'sd0);
            rem <= {3'd0, (ma < mb) ? ({ma, 1'b0} - {1'b0, mb}) : ({1'b0, ma} - {1'b0, mb})};
            d   <= {2'b0, mb};
            d3  <= {4'd0, mb} + {3'd0, mb, 1'b0};
            q   <= 56'd1;
            n   <= f ? 6'd27 : 6'd13;
          end
        end
        F_RUN: begin
          n <= n - 1'b1;
          if (n == 6'd1) st <= F_SHIFT;
          if (sq) begin
            rad <= {rad[55:0], 2'b00};
            if (!sdiff[56]) begin
              rem  <= sdiff;
              root <= {root[53:0], 1'b1};
            end else begin
              rem  <= srem;
              root <= {root[53:0], 1'b0};
            end
          end else begin
            if (!t3[56]) begin
              rem <= t3;
              q   <= {q[53:0], 2'd3};
            end else if (!t2[56]) begin
              rem <= t2;
              q   <= {q[53:0], 2'd2};
            end else if (!t1[56]) begin
              rem <= t1;
              q   <= {q[53:0], 2'd1};
            end else begin
              rem <= r4;
              q   <= {q[53:0], 2'd0};
            end
          end
        end
        F_SHIFT: begin
          // left-align the result (leading one at bit 66), then denormalise
          logic [66:0] v, m;
          logic [6:0] k;
          if (sq) v = f ? {root, 12'd0} : {root[25:0], 41'd0};
          else v = f ? {q[54:0], 12'd0} : {q[26:0], 40'd0};
          k = (nsh <= 0) ? 7'd0 : (nsh > 13'sd66) ? 7'd67 : nsh[6:0];
          m = ~({67{1'b1}} << k);
          sr  <= v >> k;
          stk <= (|(v & m)) | (rem != '0);
          st  <= F_ROUND;
        end
        F_ROUND: begin
          logic [12:0] be;
          be = (nsh > 0) ? 13'd0 : (e + (f ? 13'sd1023 : 13'sd127));
          if (f)
            res <= fp_round(
                FP_D,
                s,
                r_m,
                {
                  be[10:0], sr[65:14]
                },
                sr[13],
                sr[12],
                (|sr[11:0]) | stk,
                $signed(
                    be) >= 13'sd2047
            );
          else
            res <= fp_round(
                FP_S,
                s,
                r_m,
                {
                  32'd0, be[7:0], sr[65:43]
                },
                sr[42],
                sr[41],
                (|sr[40:0]) | stk,
                $signed(
                    be) >= 13'sd255
            );
          st <= F_DONE;
        end
        default: if (take) st <= F_IDLE;
      endcase
  end
endmodule
