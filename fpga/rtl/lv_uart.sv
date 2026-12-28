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
// lv_uart : UART of the FPGA system, with the registers of a 16550A
//
// FIFOs of 16 bytes; always 8 data bits, no parity, 1 stop bit.  The baud rate generator starts
// from BASE Hz, as if the chip had a crystal of this frequency: 1.8432 MHz, the classic value,
// gives 115200 baud with the divisor 1.  That is also the divisor after a reset, so programs that
// never set one work as well.  The received data interrupt comes with the first byte, whatever
// trigger level is set.
// ============================================================================
module lv_uart #(
    parameter int unsigned HZ   = 100_000_000,  // clk
    parameter int unsigned BASE = 1_843_200
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       acc,    // access to a register, one cycle
    input  logic       we,
    input  logic [2:0] addr,
    input  logic [7:0] wd,
    output logic [7:0] rd,
    output logic       irq,
    input  logic       rxd,
    output logic       txd,
    output logic       tx_v   // wd is a character to send
);
  logic [7:0] lcr, scr;
  logic [4:0] mcr;
  logic [3:0] ier;
  logic [15:0] div;
  logic fen, thri, oe;
  logic dlab, wr, rds;
  assign dlab = lcr[7];
  assign wr   = acc & we;
  assign rds  = acc & ~we;

  // ------------------------------------------------------------ 16 ticks for each bit
  logic [31:0] frac;
  logic [15:0] dcnt;
  logic base, tick;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      frac <= '0;
      base <= 1'b0;
      dcnt <= '0;
      tick <= 1'b0;
    end else begin
      base <= frac + BASE >= HZ;
      frac <= (frac + BASE >= HZ) ? frac + BASE - HZ : frac + BASE;
      tick <= 1'b0;
      if (base) begin
        dcnt <= dcnt + 16'd1;
        if (dcnt + 16'd1 >= div) begin  // a divisor of 0 counts as 1
          dcnt <= '0;
          tick <= 1'b1;
        end
      end
    end

  // ------------------------------------------------------------ FIFOs
  logic [7:0] tf[0:15], rf[0:15];
  logic [4:0] tw, tr, rw, rr;
  logic t_e, t_f, r_e, r_f, t_push, t_pop, r_push, r_pop;
  logic [7:0] rx_d;
  assign t_e    = tw == tr;
  assign t_f    = (tw - tr) == 5'd16;
  assign r_e    = rw == rr;
  assign r_f    = (rw - rr) == 5'd16;
  assign t_push = wr & (addr == 3'd0) & ~dlab & ~t_f;
  assign r_pop  = rds & (addr == 3'd0) & ~dlab & ~r_e;
  always_ff @(posedge clk) begin
    if (t_push) tf[tw[3:0]] <= wd;
    if (r_push & ~r_f) rf[rw[3:0]] <= rx_d;
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) {tw, tr, rw, rr} <= '0;
    else begin
      if (t_push) tw <= tw + 5'd1;
      if (t_pop) tr <= tr + 5'd1;
      if (r_push & ~r_f) rw <= rw + 5'd1;
      if (r_pop) rr <= rr + 5'd1;
      if (wr && addr == 3'd2) begin
        if (wd[1]) rr <= rw;
        if (wd[2]) tr <= tw;
      end
    end

  // ------------------------------------------------------------ transmitter
  logic [9:0] ts;  // stop bit, data, start bit
  logic [3:0] tb, tc;  // bits left, ticks
  logic tx;
  assign t_pop = tick & ~t_e & ((tb == '0) | ((tb == 4'd1) & (tc == '1)));
  assign tx    = ts[0];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ts <= '1;
      tb <= '0;
      tc <= '0;
    end else if (t_pop) begin
      ts <= {1'b1, tf[tr[3:0]], 1'b0};
      tb <= 4'd10;
      tc <= '0;
    end else if (tick && tb != '0) begin
      tc <= tc + 4'd1;
      if (tc == '1) begin
        ts <= {1'b1, ts[9:1]};
        tb <= tb - 4'd1;
      end
    end
  assign txd  = tx | mcr[4];
  assign tx_v = t_push & ~mcr[4];

  // ------------------------------------------------------------ receiver
  (* ASYNC_REG = "TRUE" *) logic [1:0] rx_s;
  logic rx, busy;
  logic [3:0] rb, rc;  // bit, ticks
  assign rx = mcr[4] ? tx : rx_s[1];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rx_s   <= '1;
      busy   <= 1'b0;
      rb     <= '0;
      rc     <= '0;
      rx_d   <= '0;
      r_push <= 1'b0;
    end else begin
      rx_s   <= {rx_s[0], rxd};
      r_push <= 1'b0;
      if (tick) begin
        rc <= rc + 4'd1;
        if (!busy) begin
          rc   <= '0;
          rb   <= '0;
          busy <= ~rx;
        end else if (rc == 4'd6) begin  // the middle of a bit
          rb <= rb + 4'd1;
          if (rb == '0) busy <= ~rx;  // start bit
          else if (rb <= 4'd8) rx_d <= {rx, rx_d[7:1]};
          else begin
            busy   <= 1'b0;
            r_push <= rx;  // without a stop bit it is no byte
          end
        end
      end
    end

  // ------------------------------------------------------------ registers
  logic i_ls, i_rx, i_tx;
  logic [3:0] iir;
  assign i_ls = ier[2] & oe;
  assign i_rx = ier[0] & ~r_e;
  assign i_tx = ier[1] & thri;
  assign iir  = i_ls ? 4'd6 : i_rx ? 4'd4 : i_tx ? 4'd2 : 4'd1;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) irq <= 1'b0;
    else irq <= ~iir[0];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      lcr  <= 8'h03;
      scr  <= '0;
      mcr  <= '0;
      ier  <= '0;
      div  <= 16'd1;
      fen  <= 1'b0;
      thri <= 1'b0;
      oe   <= 1'b0;
    end else begin
      if (rds && addr == 3'd2 && iir == 4'd2) thri <= 1'b0;
      if (rds && addr == 3'd5) oe <= 1'b0;
      if (r_push & r_f) oe <= 1'b1;
      if (t_pop && tw - tr == 5'd1) thri <= 1'b1;
      if (t_push) thri <= 1'b0;
      if (wr)
        case (addr)
          3'd0: if (dlab) div[7:0] <= wd;
          3'd1:
          if (dlab) div[15:8] <= wd;
          else begin
            ier <= wd[3:0];
            if (wd[1] & ~ier[1] & t_e) thri <= 1'b1;
          end
          3'd2: fen <= wd[0];
          3'd3: lcr <= wd;
          3'd4: mcr <= wd[4:0];
          3'd7: scr <= wd;
          default: ;
        endcase
    end
  always_comb
    case (addr)
      3'd0: rd = dlab ? div[7:0] : r_e ? 8'd0 : rf[rr[3:0]];
      3'd1: rd = dlab ? div[15:8] : {4'd0, ier};
      3'd2: rd = {fen, fen, 2'b00, iir};
      3'd3: rd = lcr;
      3'd4: rd = {3'd0, mcr};
      3'd5: rd = {1'b0, t_e & (tb == '0), t_e, 3'd0, oe, ~r_e};
      3'd6: rd = mcr[4] ? {mcr[3], mcr[2], mcr[0], mcr[1], 4'd0} : 8'hb0;  // the other side is always ready
      default: rd = scr;
    endcase
endmodule
