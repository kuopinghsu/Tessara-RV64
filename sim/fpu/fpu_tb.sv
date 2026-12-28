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
// fpu_tb : flat wrapper around lv_fpu for the SoftFloat comparison test
// ============================================================================
module fpu_tb import lv_pkg::*; (
  input  logic clk, rst_n, req,
  input  logic [5:0] op, input logic fmt, input logic [2:0] rm,
  input  logic [63:0] a, b, c, ia,
  output logic [63:0] y, output logic [4:0] f,
  output logic done, output logic [63:0] dy, output logic [4:0] df,
  input  logic take, kill,
  output logic [3:0] lat, output logic [1:0] cls
);
  lv_fpu_if i();
  assign i.req = req; assign i.op = op; assign i.fmt = fmt; assign i.rm = rm;
  assign i.a = a; assign i.b = b; assign i.c = c; assign i.ia = ia;
  assign i.div_take = take; assign i.div_kill = kill; assign i.div_sel = 1'b0;
  assign y = i.rsp_data; assign f = i.rsp_flags; assign done = i.div_done; assign dy = i.div_data; assign df = i.div_flags;
  assign cls = fp_class(op); assign lat = fp_latency(cls, fmt);
  lv_fpu u (.clk, .rst_n, .fp(i));
endmodule
