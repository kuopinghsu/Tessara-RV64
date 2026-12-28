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
// lv_soc_boot : boot memory, block RAM with the boot program (fpga/boot) from the bitstream
//
// The lower half cannot be written, so the program is still there after a reset; the upper half is
// for its data.  One transfer at a time, a beat every second cycle: only the boot program runs from
// here.
// ============================================================================
module lv_soc_boot
  import lv_soc_pkg::*;
#(
    parameter int unsigned KB   = 32,
    parameter              INIT = "boot.mem"
) (
    input  logic     clk,
    input  logic     rst_n,
    input  axi_req_t req,
    output axi_rsp_t rsp
);
  localparam int unsigned N = KB * 64, IW = $clog2(N);  // words of 16 bytes
  typedef enum logic [2:0] {
    IDLE,
    READ,
    RDATA,
    WRITE,
    WRESP
  } state_e;
  state_e st;
  ax_t a;
  logic [7:0] beat;
  logic [DW-1:0] q;
  (* ram_style = "block" *) logic [DW-1:0] mem[0:N-1];
  initial $readmemh(INIT, mem);

  // address of the next beat, all beats have 16 bytes
  function automatic logic [AW-1:0] next_addr(input ax_t x);
    logic [AW-1:0] n, m;
    n = x.addr + AW'(16);
    m = AW'({x.len, 4'hf});
    return (x.burst == 2'b10) ? (x.addr & ~m) | (n & m) : n;
  endfunction

  logic we;
  assign we = (st == WRITE) & req.wvalid & a.addr[IW+3];  // upper half
  always_ff @(posedge clk) begin
    if (st == READ) q <= mem[a.addr[4+:IW]];
    if (we) for (int i = 0; i < DW / 8; i++) if (req.w.strb[i]) mem[a.addr[4+:IW]][i*8+:8] <= req.w.data[i*8+:8];
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      st   <= IDLE;
      beat <= '0;
      a    <= '0;
    end else
      case (st)
        IDLE: begin
          beat <= '0;
          if (req.arvalid) begin
            a  <= req.ar;
            st <= READ;
          end else if (req.awvalid) begin
            a  <= req.aw;
            st <= WRITE;
          end
        end
        READ: st <= RDATA;
        RDATA:
        if (req.rready) begin
          a.addr <= next_addr(a);
          beat   <= beat + 8'd1;
          st     <= (beat == a.len) ? IDLE : READ;
        end
        WRITE:
        if (req.wvalid) begin
          a.addr <= next_addr(a);
          if (req.w.last) st <= WRESP;
        end
        WRESP: if (req.bready) st <= IDLE;
        default: st <= IDLE;
      endcase

  assign rsp.arready = st == IDLE;
  assign rsp.awready = (st == IDLE) & ~req.arvalid;
  assign rsp.wready  = st == WRITE;
  assign rsp.rvalid  = st == RDATA;
  assign rsp.r       = '{data: q, id: a.id, resp: 2'b00, last: beat == a.len};
  assign rsp.bvalid  = st == WRESP;
  assign rsp.b       = '{id: a.id, resp: 2'b00};
endmodule
