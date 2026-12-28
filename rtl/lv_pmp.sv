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
// lv_pmp : physical memory protection, checks one access against all entries (combinational)
//
// There is one instance for instruction fetches (lv_frontend, stage F2) and one for each memory
// pipeline (lv_lsu, stage M3).  lv_csr delivers the PMP_N entries already decoded.
//
// The regions have a granularity of 4 KiB, so only the page number is compared: aligned accesses,
// fetch blocks and the prefetched lines behind them never cross a page.  All entries are compared
// in parallel, as a range (TOR) or as an aligned region (NAPOT); a tree then finds the first one
// that matches, whose permission decides.  For machine mode only locked entries count.  Without a
// match only machine mode has access.
// ============================================================================
module lv_pmp
  import lv_pkg::*;
(
    input  pmpe_t [PMP_N-1:0] pmp,
    input  logic  [ PAW-1:12] ppn,
    input  logic              m,    // machine mode: only locked entries restrict it
    input  logic              x,
    r,
    w,  // kind of access, one-hot
    output logic              deny
);
  localparam int unsigned N = 1 << $clog2(PMP_N);
  logic [PMP_N-1:0] lt, hit, bad;
  always_comb
    for (int i = 0; i < PMP_N; i++) begin
      lt[i] = ppn < pmp[i].addr;
      hit[i] = (pmp[i].napot & (((ppn ^ pmp[i].addr) & ~pmp[i].mask) == '0))
             | (pmp[i].tor & lt[i] & ((i == 0) ? 1'b1 : ~lt[(i == 0) ? 0 : i-1]));
      bad[i] = hit[i] ? ~((m & ~pmp[i].l) | (x & pmp[i].x) | (r & pmp[i].r) | (w & pmp[i].w)) : ~m;
    end
  // binary tree in heap order: node k prefers 2k to 2k+1, node 1 is the result
  always_comb begin
    logic [2*N-1:0] th, tb;
    th = '0;
    tb = '0;
    for (int i = 0; i < N; i++) begin
      th[N+i] = (i < PMP_N) ? hit[(i < PMP_N) ? i : 0] : 1'b0;
      tb[N+i] = (i < PMP_N) ? bad[(i < PMP_N) ? i : 0] : ~m;
    end
    for (int k = N - 1; k > 0; k--) begin
      th[k] = th[2*k] | th[2*k+1];
      tb[k] = th[2*k] ? tb[2*k] : tb[2*k+1];
    end
    deny = tb[1];
  end
endmodule
