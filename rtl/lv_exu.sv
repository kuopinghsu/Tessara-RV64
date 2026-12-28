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
// lv_exu.sv : integer execution units
//
//   lv_alu  one cycle: RV64I, Zba, Zbb, Zbs and Zicond, except multiplication, division and bit
//           count.  Every integer queue has one
//   lv_bru  branch unit: outcome of conditional branches and target of JALR, compared with the
//           prediction; queues 0 to NBR-1 have one
//   lv_mul  pipelined multiplier, 64 x 64 bits, 3 cycles; also counts bits (cpop)
//   lv_div  divider, radix-4, one division at a time; the time depends on the operands, because
//           leading zeros are skipped.  Keeps its result until it is taken
// ============================================================================
// The control signals come decoded from a register (alu_dec), so the operands meet no decoder.
module lv_alu
  import lv_pkg::*;
(
    input  aluc_t        c,
    input  logic  [63:0] a,
    input  logic  [63:0] b,
    input  logic  [63:0] x,  // result of another unit, selected by c.r_x
    output logic  [63:0] y
);
  // adder with zero extension and pre-shift of operand a
  logic [63:0] aw, ax, sum;
  logic cy, lt, eqz;
  assign aw = {a[63:32] & {32{~c.zx}}, a[31:0]};
  lv_aomux #(
      .N(4),
      .W(64)
  ) u_ax (
      .sel(c.shn),
      .d  ({{aw[60:0], 3'b0}, {aw[61:0], 2'b0}, {aw[62:0], 1'b0}, aw}),
      .y  (ax)
  );
  assign {cy, sum} = {1'b0, ax} + {1'b0, b ^ {64{c.sub}}} + 65'(c.sub);
  assign lt = (a[63] ^ b[63]) ? (c.uns ? b[63] : a[63]) : ~cy;
  assign eqz = (b == '0);

  // shifter: one right-shift funnel handles left shifts by bit reversal
  logic [5:0] sh;
  logic [63:0] si, sr, so, smask, sfill;
  function automatic logic [63:0] rev(input logic [63:0] v);
    for (int i = 0; i < 64; i++) rev[i] = v[63-i];
  endfunction
  always_comb begin
    sh = c.w ? {1'b0, b[4:0]} : b[5:0];
    si = aw;
    if (c.w) begin
      if (c.rot) si = {a[31:0], a[31:0]};
      else if (c.arith) si = {{32{a[31]}}, a[31:0]};
      else if (c.left) si = {a[31:0], 32'd0};  // bits leave through the top
      else si = {32'd0, a[31:0]};
    end
    if (c.left) si = rev((c.w && !c.rot) ? {32'd0, a[31:0]} : si);
    sr    = si >> sh;
    smask = ~({64{1'b1}} >> sh);
    sfill = c.rot ? (si << (7'd64 - {1'b0, sh})) : {64{c.arith & si[63]}};
    if (c.rot) so = sr | ((sh == 6'd0) ? 64'd0 : sfill);
    else so = sr | (smask & sfill);
    if (c.left) so = rev(so);
  end

  // counts
  logic [63:0] ci;
  logic [ 6:0] czn;
  logic [ 5:0] cn;
  logic        cz;
  always_comb begin
    // leading zeros of a, or of a reversed for CTZ; W: ones end the count at 32
    ci = c.clz ? a : rev(a);
    if (c.w) ci = {c.clz ? a[31:0] : ci[63:32], 32'hffff_ffff};
    czn = cz ? 7'd64 : {1'b0, cn};
  end
  lv_lzc #(
      .W(64)
  ) u_cz (
      .a(ci),
      .n(cn),
      .z(cz)
  );

  // logic unit and everything else that needs little time
  logic [63:0] lb, orcb, rev8, misc;
  always_comb begin
    lb = (c.bit1 ? 64'd1 << b[5:0] : b) ^ {64{c.inv}};
    for (int i = 0; i < 8; i++) begin
      orcb[i*8+:8] = {8{|a[i*8+:8]}};
      rev8[i*8+:8] = a[(7-i)*8+:8];
    end
    misc = ({64{c.cnt}} & {57'd0, czn}) | ({64{c.sxb}} & {{56{a[7]}}, a[7:0]}) | ({64{c.sxh}} & {{48{a[15]}}, a[15:0]}) |
           ({64{c.zxh}} & {48'd0, a[15:0]}) | ({64{c.orcb}} & orcb) | ({64{c.rev8}} & rev8) | {63'd0, c.bext & (|(a & lb))} |
           ({64{c.r_x}} & x);
    misc[0] |= c.lt & lt;
  end

  // result: one AND-OR; the upper half of a 32-bit result repeats bit 31
  logic pa, pb;
  logic [63:0] r;
  logic [ 7:0] s;
  assign pa = (c.max & ~lt) | (c.min & lt) | (c.czeqz & ~eqz) | (c.cznez & eqz);
  assign pb = (c.max & lt) | (c.min & ~lt) | c.r_b;
  assign s  = {1'b1, pb, pa, c.r_xor, c.r_or, c.r_and, c.r_sh, c.r_sum};
  lv_aomux #(
      .N(8),
      .W(32)
  ) u_lo (
      .sel(s),
      .y(r[31:0]),
      .d({
        misc[31:0],
        b[31:0],
        a[31:0],
        a[31:0] ^ lb[31:0],
        a[31:0] | lb[31:0],
        a[31:0] & lb[31:0],
        so[31:0],
        sum[31:0]
      })
  );
  lv_aomux #(
      .N(8),
      .W(32)
  ) u_hi (
      .sel(s & {8{~c.w}}),
      .y(r[63:32]),
      .d({
        misc[63:32],
        b[63:32],
        a[63:32],
        a[63:32] ^ lb[63:32],
        a[63:32] | lb[63:32],
        a[63:32] & lb[63:32],
        so[63:32],
        sum[63:32]
      })
  );
  assign y = {r[63:32] | {32{c.w & r[31]}}, r[31:0]};
endmodule

// Branch unit.  Direct branch targets were already checked in the decode stage,
// so conditional branches only compare directions.
module lv_bru
  import lv_pkg::*;
(
    input  logic    [ 5:0] op,
    input  logic    [63:0] a,
    input  logic    [63:0] b,
    input  logic    [31:0] imm,
    input  vpc_t           pc,
    input  logic           rvc,
    input  brinfo_t        bi,
    output logic           misp,
    output logic           taken,
    output vpc_t           target,  // correct next PC if taken
    output vpc_t           link,
    output vpc_t           brpc     // last halfword of the branch
);
  logic cmp, inv, jalr, jmis;
  logic [63:0] jt, si;
  vpc_t jtc;
  assign jalr = op[3];
  // op[2:0] is funct3: bit 2 less than, bit 1 unsigned, bit 0 inverted.  The comparison is the late signal: the sign bits, the
  // inversion and the prediction are combined before they meet it.
  assign cmp = op[2] ? (a < b) : (a == b);
  assign inv = op[0] ^ (op[2] & ~op[1] & (a[63] ^ b[63]));
  assign taken = jalr | (cmp ^ inv);
  assign si = {{32{imm[31]}}, imm};
  assign jt = a + si;
  // a non-canonical target is mapped to a non-canonical 40-bit PC
  assign jtc  = (jt[63:39] == {25{jt[38]}} || jt[63:39] == 25'd0)
              ? {jt[39:1], 1'b0} : {~jt[38], jt[38:1], 1'b0};
  assign target = jalr ? jtc : pc + {{8{imm[31]}}, imm};
  assign link = pc + (rvc ? 40'd2 : 40'd4);
  assign brpc = rvc ? pc : pc + 40'd2;
  // "a + imm is the predicted target" without an adder, bit 0 of the sum does not matter.  A predicted target that is not
  // canonical counts as wrong: the redirect then goes to the same address again.
  logic [63:0] tg, cy;
  assign tg = {{24{bi.target[VAW-1]}}, bi.target};
  assign cy = (a & si) | ((a | si) & ~tg);  // carry out of each bit, if the sum is the target
  assign jmis = ~bi.taken | (bi.target[VAW-1] ^ bi.target[VAW-2]) | (a[63:1] ^ si[63:1] ^ tg[63:1]) != {cy[62:1], a[0] & si[0]};
  assign misp = jalr ? jmis : cmp ^ (inv ^ bi.taken);
endmodule

// Pipelined 64x64 multiplier and population count, 3 cycles
module lv_mul
  import lv_pkg::*;
(
    input  logic        clk,
    input  logic [ 5:0] op,   // funct3 or MUL_CPOP
    input  logic        w,
    input  logic [63:0] a,
    input  logic [63:0] b,
    output logic [63:0] y     // valid (combinationally) in the third cycle
);
  // cycle 1: unsigned product as sum and carry; bits per byte
  logic [127:0] ps, pc, s1, c1;
  logic [63:0] na, nb;  // correction of the upper half for negative operands
  logic [7:0][3:0] n8, n8q;
  logic sa, sb, w1, w2, hi1, hi2, cp1, cp2;
  lv_mul_csa #(
      .P(64)
  ) u_csa (
      .a,
      .b,
      .s(ps),
      .c(pc)
  );
  assign sa = (op[2:0] == 3'd1) | (op[2:0] == 3'd2);
  assign sb = (op[2:0] == 3'd1);
  always_comb
    for (int i = 0; i < 8; i++) begin
      logic [7:0]      x;
      logic [3:0][1:0] n2;
      logic [1:0][2:0] n4;
      x = (w && i >= 4) ? 8'd0 : a[8*i+:8];
      for (int k = 0; k < 4; k++) n2[k] = {1'b0, x[2*k]} + {1'b0, x[2*k+1]};
      for (int k = 0; k < 2; k++) n4[k] = {1'b0, n2[2*k]} + {1'b0, n2[2*k+1]};
      n8[i] = {1'b0, n4[0]} + {1'b0, n4[1]};
    end
  always_ff @(posedge clk) begin
    s1  <= ps;
    c1  <= pc;
    n8q <= n8;
    na  <= ~(b &{64{sa & a[63]}});
    nb  <= ~(a &{64{sb & b[63]}});
    hi1 <= (op[2:0] != 3'd0);
    cp1 <= op[3];
    w1  <= w;
  end
  // cycle 2: s1 + c1 - correction (as complement; the two ones go into the free places of the carries)
  logic [63:0] ta, tb, ua, ub;
  logic [127:0] sq;
  logic [6:0] n, nq;
  assign ta = s1[127:64] ^ c1[127:64] ^ na;
  assign tb = {(s1[126:64] & c1[126:64]) | (s1[126:64] & na[62:0]) | (c1[126:64] & na[62:0]), 1'b1};
  assign ua = ta ^ tb ^ nb;
  assign ub = {(ta[62:0] & tb[62:0]) | (ta[62:0] & nb[62:0]) | (tb[62:0] & nb[62:0]), 1'b1};
  always_comb begin
    logic [3:0][4:0] n16;
    for (int i = 0; i < 4; i++) n16[i] = {1'b0, n8q[2*i]} + {1'b0, n8q[2*i+1]};
    n = ({2'b0, n16[0]} + {2'b0, n16[1]}) + ({2'b0, n16[2]} + {2'b0, n16[3]});
  end
  always_ff @(posedge clk) begin
    sq  <= {ua, s1[63:0]} + {ub, c1[63:0]};
    nq  <= n;
    hi2 <= hi1;
    cp2 <= cp1;
    w2  <= w1;
  end
  // cycle 3: select
  assign y = cp2 ? {57'd0, nq} : w2 ? {{32{sq[31]}}, sq[31:0]} : hi2 ? sq[127:64] : sq[63:0];
endmodule

// Radix-4 restoring divider with leading-zero skipping
module lv_div (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic [ 2:0] op,     // funct3: 4 div, 5 divu, 6 rem, 7 remu
    input  logic        w,
    input  logic [63:0] a,
    input  logic [63:0] b,
    input  logic        kill,
    output logic        busy,
    output logic        done,   // held until taken
    input  logic        take,
    output logic [63:0] y
);
  typedef enum logic [2:0] {
    D_IDLE,
    D_NORM,
    D_SHIFT,
    D_RUN,
    D_FIX,
    D_DONE
  } st_e;
  st_e st;
  logic sgn, isrem, isw, nq, nr, dz;
  logic [63:0] q, d, r;  // q: dividend shifting out / quotient shifting in
  logic [66:0] d3;
  logic [ 5:0] n;  // remaining radix-4 digits
  logic [63:0] ea, eb;
  assign sgn = ~op[0];
  always_comb begin
    ea = w ? {{32{sgn & a[31]}}, a[31:0]} : a;
    eb = w ? {{32{sgn & b[31]}}, b[31:0]} : b;
  end
  logic [6:0] lz;
  logic       lzz;
  assign lz[6] = lzz;
  lv_lzc #(
      .W(64)
  ) u_lzc (
      .a(q),
      .n(lz[5:0]),
      .z(lzz)
  );
  logic [5:0] lzq;
  logic [66:0] r4, s1, s2, s3;
  assign r4   = {1'b0, r, q[63:62]};
  assign s1   = r4 - {3'b0, d};
  assign s2   = r4 - {2'b0, d, 1'b0};
  assign s3   = r4 - d3;
  assign busy = (st != D_IDLE);
  assign done = (st == D_DONE);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= D_IDLE;
      q <= '0;
      d <= '0;
      r <= '0;
      d3 <= '0;
      n <= '0;
      isrem <= 0;
      isw <= 0;
      nq <= 0;
      nr <= 0;
      dz <= 0;
      lzq <= '0;
      y <= '0;
    end else if (kill) st <= D_IDLE;
    else
      case (st)
        D_IDLE:
        if (start) begin
          st    <= D_NORM;
          isrem <= op[1];
          isw   <= w;
          nq    <= sgn & (ea[63] ^ eb[63]) & (eb != '0);
          nr    <= sgn & ea[63];
          dz    <= (eb == '0);
          q     <= (sgn & ea[63]) ? -ea : ea;
          d     <= (sgn & eb[63]) ? -eb : eb;
          r     <= '0;
        end
        D_NORM: begin
          d3  <= {3'b0, d} + {2'b0, d, 1'b0};
          lzq <= {lz[6] ? 5'd31 : lz[5:1], 1'b0};
          n   <= 6'd32 - {1'b0, (lz[6] ? 5'd31 : lz[5:1])};
          st  <= D_SHIFT;
        end
        D_SHIFT: begin
          q  <= q << lzq;
          st <= D_RUN;
        end
        D_RUN: begin
          if (!s3[66]) begin
            r <= s3[63:0];
            q <= {q[61:0], 2'd3};
          end else if (!s2[66]) begin
            r <= s2[63:0];
            q <= {q[61:0], 2'd2};
          end else if (!s1[66]) begin
            r <= s1[63:0];
            q <= {q[61:0], 2'd1};
          end else begin
            r <= r4[63:0];
            q <= {q[61:0], 2'd0};
          end
          n <= n - 1'b1;
          if (n == 6'd1) st <= D_FIX;
        end
        D_FIX: begin
          logic [63:0] v;
          v = isrem ? (nr ? -r : r) : dz ? '1 : (nq ? -q : q);
          y  <= isw ? {{32{v[31]}}, v[31:0]} : v;
          st <= D_DONE;
        end
        default: if (take) st <= D_IDLE;
      endcase
  end
endmodule
