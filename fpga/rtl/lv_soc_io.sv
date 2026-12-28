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
// lv_soc_io : devices of the FPGA system: CLINT, PLIC (lv_plic), UART (lv_uart), test finisher and
// information registers (addresses: lv_soc_pkg)
//
// One access at a time.  The core makes only single, naturally aligned accesses here, up to 8
// bytes; the data are where the address puts them on the bus.  An address without a device gives an
// error, which the core reports as an access fault.
//
// The time of the CLINT counts with 10 MHz, derived from the clock (MHZ), and goes on while the
// core is in reset.
// ============================================================================
module lv_soc_io
  import lv_soc_pkg::*;
#(
    parameter int unsigned MHZ       = 100,
    parameter int unsigned UART_BASE = 1_843_200
) (
    input  logic        clk,
    input  logic        por_n,      // power-on reset: bus and time
    input  logic        rst_n,      // reset of the system: devices
    input  axi_req_t    req,
    output axi_rsp_t    rsp,
    input  logic        ddr_ready,
    output logic [63:0] mtime,
    output logic        msip,
    output logic        mtip,
    output logic        meip,
    output logic        seip,
    output logic        reboot,     // the program asks for a reset
    output logic        off,        // the program has ended
    output logic        fail,       // with an error
    input  logic [3:0][63:0] start, // program to start, see lv_soc_load
    output logic        start_clr,
    output logic        con_v,      // copy of the characters written to the UART
    output logic [ 7:0] con_d,
    input  logic        uart_rxd,
    output logic        uart_txd
);
  // ------------------------------------------------------------ bus
  typedef enum logic [1:0] {
    IDLE,
    ACC,
    RESP
  } state_e;
  state_e st;
  logic we;
  logic [31:0] a;
  logic [IDW-1:0] id;
  logic [63:0] wd, rd, rd_n;
  logic [7:0] ws;
  logic err, err_n;
  always_ff @(posedge clk or negedge por_n)
    if (!por_n) begin
      st  <= IDLE;
      we  <= 1'b0;
      a   <= '0;
      id  <= '0;
      wd  <= '0;
      ws  <= '0;
      rd  <= '0;
      err <= 1'b0;
    end else
      case (st)
        IDLE:
        if (req.arvalid) begin
          st <= ACC;
          we <= 1'b0;
          a  <= req.ar.addr[31:0];
          id <= req.ar.id;
        end else if (req.awvalid & req.wvalid) begin
          st <= ACC;
          we <= 1'b1;
          a  <= req.aw.addr[31:0];
          id <= req.aw.id;
          wd <= req.aw.addr[3] ? req.w.data[127:64] : req.w.data[63:0];
          ws <= req.aw.addr[3] ? req.w.strb[15:8] : req.w.strb[7:0];
        end
        ACC: begin
          st  <= RESP;
          rd  <= rd_n;
          err <= err_n;
        end
        default: if (we ? req.bready : req.rready) st <= IDLE;
      endcase
  assign rsp.arready = st == IDLE;
  assign rsp.awready = (st == IDLE) & ~req.arvalid & req.wvalid;
  assign rsp.wready  = (st == IDLE) & ~req.arvalid & req.awvalid;
  assign rsp.rvalid  = (st == RESP) & ~we;
  assign rsp.r       = '{data: {2{rd}}, id: id, resp: {2{err}}, last: 1'b1};
  assign rsp.bvalid  = (st == RESP) & we;
  assign rsp.b       = '{id: id, resp: {2{err}}};

  // ------------------------------------------------------------ devices
  logic s_fin, s_inf, s_clint, s_plic, s_uart, acc;
  assign s_fin   = a[31:12] == 20'h00100;
  assign s_inf   = a[31:12] == 20'h00101;
  assign s_clint = a[31:16] == 16'h0200;
  assign s_plic  = a[31:26] == 6'b000011;
  assign s_uart  = a[31:8] == 24'h100000;
  assign acc     = (st == ACC) & (~we | (ws != '0));  // a write without bytes ends a burst of a core that was reset
  assign err_n   = ~(s_fin | s_inf | s_clint | s_plic | s_uart);
  logic [31:0] w32, plic_rd;
  logic [7:0] uart_rd;
  logic [63:0] clint_rd, inf_rd;
  assign w32 = a[2] ? wd[63:32] : wd[31:0];
  assign rd_n = s_uart ? {8{uart_rd}} : s_plic ? {2{plic_rd}} : s_clint ? clint_rd : s_inf ? inf_rd : '0;

  // ---- information
  always_comb
    case (a[11:3])
      9'd0:    inf_rd = {32'(MHZ), 32'(ddr_ready)};
      9'd1:    inf_rd = 64'(lv_pkg::DW);
      9'd4, 9'd5, 9'd6, 9'd7: inf_rd = start[a[4:3]];
      default: inf_rd = '0;
    endcase

  assign start_clr = acc & we & s_inf & (a[11:3] == 9'd4);

  // ---- test finisher
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      reboot <= 1'b0;
      off    <= 1'b0;
      fail   <= 1'b0;
    end else if (acc && we && s_fin && a[11:2] == '0)
      case (w32[15:0])
        16'h5555: off <= 1'b1;
        16'h3333: {off, fail} <= 2'b11;
        16'h7777: reboot <= 1'b1;
        default:  ;
      endcase

  // ---- CLINT: the time counts with 10 MHz and goes on during a reset
  logic [7:0] frac;
  logic tick;
  logic [63:0] cmp;
  always_ff @(posedge clk or negedge por_n)
    if (!por_n) begin
      frac  <= '0;
      tick  <= 1'b0;
      mtime <= '0;
    end else begin
      tick <= frac + 8'd10 >= 8'(MHZ);
      frac <= (frac + 8'd10 >= 8'(MHZ)) ? frac + 8'd10 - 8'(MHZ) : frac + 8'd10;
      if (tick) mtime <= mtime + 64'd1;
      if (acc && we && s_clint && a[15:3] == 13'h17ff)
        for (int i = 0; i < 8; i++) if (ws[i]) mtime[i*8+:8] <= wd[i*8+:8];
    end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      msip <= 1'b0;
      mtip <= 1'b0;
      cmp  <= '1;
    end else begin
      mtip <= mtime >= cmp;
      if (acc && we && s_clint) begin
        if (a[15:2] == '0 && ws[0]) msip <= wd[0];
        if (a[15:3] == 13'h0800) for (int i = 0; i < 8; i++) if (ws[i]) cmp[i*8+:8] <= wd[i*8+:8];
      end
    end
  always_comb
    case (a[15:3])
      13'h0000: clint_rd = 64'(msip);
      13'h0800: clint_rd = cmp;
      13'h17ff: clint_rd = mtime;
      default:  clint_rd = '0;
    endcase

  // ---- UART and PLIC
  logic uart_irq;
  lv_uart #(
      .HZ  (MHZ * 1_000_000),
      .BASE(UART_BASE)
  ) u_uart (
      .clk,
      .rst_n,
      .acc (acc & s_uart),
      .we,
      .addr(a[2:0]),
      .wd  (wd[{a[2:0], 3'd0}+:8]),
      .rd  (uart_rd),
      .irq (uart_irq),
      .rxd (uart_rxd),
      .txd (uart_txd),
      .tx_v(con_v)
  );
  assign con_d = wd[{a[2:0], 3'd0}+:8];
  logic [31:1] src;
  always_comb begin
    src = '0;
    src[10] = uart_irq;
  end
  lv_plic u_plic (
      .clk,
      .rst_n,
      .acc (acc & s_plic),
      .we,
      .addr(a[25:0]),
      .wd  (w32),
      .rd  (plic_rd),
      .src,
      .irq ({seip, meip})
  );
endmodule
