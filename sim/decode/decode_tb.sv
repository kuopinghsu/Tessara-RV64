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
// decode_tb : lv_rvc and lv_decode as stage D connects them, for the comparison with Spike
//
// decode_test.cpp tries the encodings and compares what is legal and which register is written, and
// for compressed instructions also the effect of the expansion.
// ============================================================================
module decode_tb import lv_pkg::*; (input logic [31:0] raw, input logic [1:0] prv, input logic fs_off, input logic [2:0] frm, input logic tvm, tw, tsr, input logic [3:0] cbe,
  output logic exc, output logic [4:0] cause, output logic [31:0] x, output logic [31:0] inst, output logic [2:0] cbo,
  output logic rd_v, rd_fp, output logic [4:0] rd);
  logic is32, cill; logic [31:0] cx; dec_t d;
  assign is32 = raw[1:0] == 2'b11;                       // as in lv_frontend.sv
  lv_rvc u_c (.c(raw[15:0]), .x(cx), .ill(cill));
  assign x = is32 ? raw : cx;
  lv_decode u_d (.i(x), .c(raw), .rvc_ill(~is32 & cill), .rvc(~is32), .prv, .fs_off, .frm, .tvm, .tw, .tsr, .cbe, .d);
  assign exc = d.exc; assign cause = d.cause; assign inst = d.inst; assign rd_v = d.rd_v; assign rd_fp = d.rd_fp; assign rd = d.rd;
  assign cbo = (d.fu != FU_AMO) ? 3'd0 : is_cbz(d.op[4:0]) ? 3'd4 : is_cbo(d.op[4:0]) ? {1'b0, d.op[1:0]} : 3'd0;
endmodule
