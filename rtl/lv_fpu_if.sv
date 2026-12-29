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
// lv_fpu_if : attachment point for floating-point units of any latency
//
// lv_core sends the requests through the modport core, the unit answers through the modport unit.
// lv_fpu is the unit that comes with the core.  Another one can take its place, without a change of
// the core, if it keeps to this contract:
//
//   * The latency of every (class, format) pair is a package parameter (lv_pkg::FP_LAT_*).  Single
//     and double precision are independent.
//   * Fixed-latency classes (FMA, CONV, MISC): a request accepted in cycle t must drive rsp_* in
//     cycle t + L - 1, where t is the first cycle in which req is high and L = fp_latency(class,
//     format), 2 <= L <= FP_LAT_MAX.  The unit has to be fully pipelined.  The core reserves the
//     result bus when it issues, so results of different latencies never collide, and it wakes
//     consumers early, so L is also the issue-to-issue latency.
//   * Variable-latency class (DIV): one operation at a time.  div_done stays high with stable div_*
//     data until div_take.  In a cycle with div_sel, rsp_data is the result of the divider.
//   * The unit does not have to know about flushes: results of cancelled operations are dropped by
//     the core.  div_kill aborts the iterative unit.
//   * Operands and results are 64-bit registers; singles and halves are NaN-boxed.
//   * Half precision is only converted and moved.  The operations FP_H2F and FP_F2H have the format of
//     the other side in fmt, FP_MVXH and FP_MVHX have 0 there.  Class and fmt give the latency as for
//     the other operations.
// ============================================================================
interface lv_fpu_if;
  logic       req;
  logic [5:0] op;  // lv_pkg::fpop_e
  logic       fmt;  // 0: single, 1: double
  logic [2:0] rm;  // resolved rounding mode (never DYN)
  logic [63:0] a, b, c;
  logic [63:0] ia;  // integer operand
  logic [63:0] rsp_data;  // result: of the units with a fixed latency, or of the divider with div_sel
  logic [63:0] rsp_int;  // the same if the result is an integer: these come from fewer units
  logic [4:0] rsp_flags;  // {NV, DZ, OF, UF, NX}
  // iterative unit
  logic div_done;
  logic [63:0] div_data;
  logic [4:0] div_flags;
  logic div_take;
  logic div_kill;
  logic div_sel;  // the result of this cycle is that of the divider

  modport core(
      output req, op, fmt, rm, a, b, c, ia, div_take, div_kill, div_sel,
      input rsp_data, rsp_int, rsp_flags, div_done, div_data, div_flags
  );
  modport unit(
      input req, op, fmt, rm, a, b, c, ia, div_take, div_kill, div_sel,
      output rsp_data, rsp_int, rsp_flags, div_done, div_data, div_flags
  );
endinterface
