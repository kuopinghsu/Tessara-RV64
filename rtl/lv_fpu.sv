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
// lv_fpu : reference floating-point unit behind lv_fpu_if
//
//   lv_fp_fma      add, subtract, multiply, fused multiply-add; one instance for each precision
//   lv_fp_conv     conversions, also from and to half precision
//   lv_fp_simple   sign injection, minimum and maximum, comparisons, classification, moves
//   lv_fp_divsqrt  divide and square root
//
// The first three are pipelined with a fixed latency for each precision (lv_pkg::FP_LAT_*).
// Conversions and simple operations have a second instance only if single and double precision
// differ in their latency.  A delay line follows every request and selects the unit whose result
// appears in a cycle.
//
// ALL = 0 leaves out the conversions and the divider, for a second pipe (lv_pkg::NFP); the core sends
// only operations of lv_pkg::fp_any there.
//
// Replace this module (or a single sub-unit) to attach another implementation; only the latencies
// in lv_pkg have to match.
// ============================================================================
module lv_fpu
  import lv_pkg::*;
#(
    parameter bit ALL = 1'b1
) (
    input logic clk,
    input logic rst_n,
    lv_fpu_if.unit fp
);
  logic [63:0] y_fs, y_fd, y_cv, y_ms;
  logic [4:0] f_fs, f_fd, f_cv, f_ms;
  logic [63:0] y_cv2, y_ms2;
  logic [4:0] f_cv2, f_ms2;

  lv_fp_fma #(
      .FMT(1'b0),
      .LAT(FP_LAT_FMA_S)
  ) u_fma_s (
      .clk,
      .op   (fp.op),
      .rm   (fp.rm),
      .a    (fp.a),
      .b    (fp.b),
      .c    (fp.c),
      .y    (y_fs),
      .flags(f_fs)
  );
  lv_fp_fma #(
      .FMT(1'b1),
      .LAT(FP_LAT_FMA_D)
  ) u_fma_d (
      .clk,
      .op   (fp.op),
      .rm   (fp.rm),
      .a    (fp.a),
      .b    (fp.b),
      .c    (fp.c),
      .y    (y_fd),
      .flags(f_fd)
  );
  if (ALL) begin : g_cv
    lv_fp_conv #(
        .LAT(FP_LAT_CONV_S)
    ) u_conv (
        .clk,
        .op   (fp.op),
        .fmt  (fp.fmt),
        .rm   (fp.rm),
        .a    (fp.a),
        .ia   (fp.ia),
        .y    (y_cv),
        .flags(f_cv)
    );
  end else begin : g_cv
    assign y_cv = '0;
    assign f_cv = '0;
  end
  lv_fp_simple #(
      .LAT(FP_LAT_MISC_S)
  ) u_misc (
      .clk,
      .op   (fp.op),
      .fmt  (fp.fmt),
      .rm   (fp.rm),
      .a    (fp.a),
      .b    (fp.b),
      .ia   (fp.ia),
      .y    (y_ms),
      .flags(f_ms)
  );
  // a separate double-precision instance is only needed for a different latency
  if (ALL && FP_LAT_CONV_D != FP_LAT_CONV_S) begin : g_cv2
    lv_fp_conv #(
        .LAT(FP_LAT_CONV_D)
    ) u_conv_d (
        .clk,
        .op   (fp.op),
        .fmt  (fp.fmt),
        .rm   (fp.rm),
        .a    (fp.a),
        .ia   (fp.ia),
        .y    (y_cv2),
        .flags(f_cv2)
    );
  end else begin : g_cv2
    assign y_cv2 = y_cv;
    assign f_cv2 = f_cv;
  end
  if (FP_LAT_MISC_D != FP_LAT_MISC_S) begin : g_ms2
    lv_fp_simple #(
        .LAT(FP_LAT_MISC_D)
    ) u_misc_d (
        .clk,
        .op   (fp.op),
        .fmt  (fp.fmt),
        .rm   (fp.rm),
        .a    (fp.a),
        .b    (fp.b),
        .ia   (fp.ia),
        .y    (y_ms2),
        .flags(f_ms2)
    );
  end else begin : g_ms2
    assign y_ms2 = y_ms;
    assign f_ms2 = f_ms;
  end

  fpcls_e cls;
  assign cls = fp_class(fp.op);
  if (ALL) begin : g_div
    lv_fp_divsqrt u_div (
        .clk,
        .rst_n,
        .start (fp.req & (cls == FPC_DIV)),
        .kill  (fp.div_kill),
        .issqrt(fp.op == FP_SQRT),
        .fmt   (fp.fmt),
        .rm    (fp.rm),
        .a     (fp.a),
        .b     (fp.b),
        .done  (fp.div_done),
        .take  (fp.div_take),
        .y     (fp.div_data),
        .flags (fp.div_flags)
    );
  end else begin : g_div
    assign fp.div_done  = 1'b0;
    assign fp.div_data  = '0;
    assign fp.div_flags = '0;
  end

  // output selection follows the request through a delay line
  typedef struct packed {
    logic   v;
    fpcls_e c;
    logic   f;
  } sel_t;
  sel_t [FP_LAT_MAX:0] sr, srn;
  logic [3:0] lat;
  assign lat = fp_latency(cls, fp.fmt);
  always_comb begin
    srn = '0;
    for (int i = 0; i < FP_LAT_MAX; i++) srn[i] = sr[i+1];
    if (fp.req && cls != FPC_DIV) begin
      srn[lat-4'd2].v = 1'b1;
      srn[lat-4'd2].c = cls;
      srn[lat-4'd2].f = fp.fmt;
    end
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) sr <= '0;
    else sr <= srn;
  always_comb begin
    case (sr[0].c)
      FPC_FMA: begin
        fp.rsp_flags = sr[0].f ? f_fd : f_fs;
      end
      FPC_CONV: begin
        fp.rsp_flags = sr[0].f ? f_cv2 : f_cv;
      end
      default: begin
        fp.rsp_flags = sr[0].f ? f_ms2 : f_ms;
      end
    endcase
    if (sr[0].c == FPC_CONV) fp.rsp_int = sr[0].f ? y_cv2 : y_cv;
    else fp.rsp_int = sr[0].f ? y_ms2 : y_ms;
  end
  // the data are late: one choice among all units, the divider as well
  localparam logic CV2 = FP_LAT_CONV_D != FP_LAT_CONV_S, MS2 = FP_LAT_MISC_D != FP_LAT_MISC_S;
  logic s_ma, s_cv, s_ms;
  assign s_ma = ~fp.div_sel & (sr[0].c == FPC_FMA);
  assign s_cv = ~fp.div_sel & (sr[0].c == FPC_CONV);
  assign s_ms = ~fp.div_sel & (sr[0].c != FPC_FMA) & (sr[0].c != FPC_CONV);
  lv_aomux #(
      .N(7),
      .W(64)
  ) u_rsp (
      .sel({
        fp.div_sel,
        s_ma & sr[0].f,
        s_ma & ~sr[0].f,
        s_cv & CV2 & sr[0].f,
        s_cv & ~(CV2 & sr[0].f),
        s_ms & MS2 & sr[0].f,
        s_ms & ~(MS2 & sr[0].f)
      }),
      .d({fp.div_data, y_fd, y_fs, y_cv2, y_cv, y_ms2, y_ms}),
      .y(fp.rsp_data)
  );
  wire unused = &{1'b0, sr[0].v};
endmodule
