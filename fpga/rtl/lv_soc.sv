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
// lv_soc : the core with boot memory, devices and an AXI port for the main memory; one clock
//
//   lv_top       the core with its memories and the debug module
//   lv_soc_bus   connects it with the main memory, the boot memory and the devices
//   lv_soc_boot  boot memory
//   lv_soc_io    interrupt controllers, UART, test finisher, information registers
//   lv_soc_load  loads and starts programs from outside
//
// The core is reset by the debugger, by the program (test finisher) or by lv_soc_load.  The reset
// begins at once; the devices follow when the bus is idle, and 16 cycles later the core starts
// again.
//
// The number of instructions per cycle is that of the core, `LV_ISSUE.  Nothing here depends on an
// FPGA or a board: clocks, pads and the DDR4 controller are in the top level of the board
// (fpga/xcku5p).
// ============================================================================
module lv_soc
  import lv_soc_pkg::*;
#(
    parameter int unsigned MHZ       = 100,        // clk
    parameter int unsigned UART_BASE = 1_843_200,  // see lv_uart
    parameter int unsigned BOOT_KB   = 32,
    parameter              BOOT_INIT = "boot.mem"
) (
    input  logic     clk,
    input  logic     por_n,        // power-on reset
    // main memory, 8000_0000 to BFFF_FFFF
    input  logic     ddr_ready,
    output axi_req_t ddr_req,
    input  axi_rsp_t ddr_rsp,
    // loads and starts programs, see lv_soc_load
    input  ld_req_t  ld_req,
    output ld_rsp_t  ld_rsp,
    // UART
    input  logic     uart_rxd,
    output logic     uart_txd,
    // debugger; the low phase of TCK has to be longer than four periods of clk and all delays together
    input  logic     jtag_tck,
    input  logic     jtag_tms,
    input  logic     jtag_tdi,
    input  logic     jtag_trst_n,
    output logic     jtag_tdo,
    output logic     jtag_tdo_oe,
    // for LEDs
    output logic     running,      // the core is not in reset
    output logic     off,          // the program has ended
    output logic     fail
);
  axi_req_t m_req;
  axi_rsp_t m_rsp;
  axi_req_t [NS-1:0] s_req;
  axi_rsp_t [NS-1:0] s_rsp;

  // ------------------------------------------------------------ reset of the core, by the debugger, the program or lv_soc_load
  // It starts at once.  The devices are reset when the bus is idle, and 16 cycles later the core starts again.
  logic run, idle, dev_rst_n, ndmreset, reboot, ld_hold;
  logic [3:0] hold;
  always_ff @(posedge clk or negedge por_n)
    if (!por_n) begin
      run       <= 1'b0;
      hold      <= '0;
      dev_rst_n <= 1'b0;
    end else begin
      dev_rst_n <= run | ~idle;
      if (ndmreset | reboot | ld_hold) begin
        run  <= 1'b0;
        hold <= '0;
      end else if (!run && idle) begin
        hold <= hold + 4'd1;
        run  <= hold == '1;
      end
    end
  assign running = run;

  logic [63:0] mtime;
  logic msip, mtip, meip, seip;
  lv_top u_top (
      .clk,
      .rst_n      (run),
      .boot_pc    (BOOT_BASE),
      .dram_end   (BOOT_BASE + AW'(BOOT_KB * 1024)),
      .mtime,
      .irq_msip   (msip),
      .irq_mtip   (mtip),
      .irq_meip   (meip),
      .irq_seip   (seip),
      .wfi_idle   (),
      .dbg_rst_n  (por_n),
      .jtag_tck,
      .jtag_tms,
      .jtag_tdi,
      .jtag_trst_n,
      .jtag_tdo,
      .jtag_tdo_oe,
      .ndmreset,
      .dbg_clk_req(),
      .m_arvalid  (m_req.arvalid),
      .m_arready  (m_rsp.arready),
      .m_araddr   (m_req.ar.addr),
      .m_arid     (m_req.ar.id),
      .m_arlen    (m_req.ar.len),
      .m_arsize   (m_req.ar.size),
      .m_arburst  (m_req.ar.burst),
      .m_rvalid   (m_rsp.rvalid),
      .m_rready   (m_req.rready),
      .m_rdata    (m_rsp.r.data),
      .m_rid      (m_rsp.r.id),
      .m_rresp    (m_rsp.r.resp),
      .m_rlast    (m_rsp.r.last),
      .m_awvalid  (m_req.awvalid),
      .m_awready  (m_rsp.awready),
      .m_awaddr   (m_req.aw.addr),
      .m_awid     (m_req.aw.id),
      .m_awlen    (m_req.aw.len),
      .m_awsize   (m_req.aw.size),
      .m_awburst  (m_req.aw.burst),
      .m_wvalid   (m_req.wvalid),
      .m_wready   (m_rsp.wready),
      .m_wdata    (m_req.w.data),
      .m_wstrb    (m_req.w.strb),
      .m_wlast    (m_req.w.last),
      .m_bvalid   (m_rsp.bvalid),
      .m_bready   (m_req.bready),
      .m_bid      (m_rsp.b.id),
      .m_bresp    (m_rsp.b.resp)
  );

  lv_soc_bus u_bus (
      .clk,
      .rst_n(por_n),
      .run,
      .idle,
      .m_req,
      .m_rsp,
      .s_req,
      .s_rsp
  );

  // ------------------------------------------------------------ the main memory belongs to the core or to lv_soc_load
  logic own, start_clr, con_v;
  logic [7:0] con_d;
  logic [3:0][63:0] start;
  axi_req_t ld_ddr;
  axi_rsp_t ld_ddr_rsp;
  assign own = ld_hold & ~run & idle;  // hold falls only between two writes, and the core starts 16 cycles after it
  always_comb begin
    ddr_req      = own ? ld_ddr : s_req[S_DDR];
    s_rsp[S_DDR] = ddr_rsp;
    ld_ddr_rsp   = ddr_rsp;
    if (own) s_rsp[S_DDR] = '0;
    else ld_ddr_rsp = '0;
  end
  lv_soc_load u_load (
      .clk,
      .rst_n  (por_n),
      .ld_req,
      .ld_rsp,
      .own,
      .ddr_req(ld_ddr),
      .ddr_rsp(ld_ddr_rsp),
      .hold   (ld_hold),
      .start,
      .start_clr,
      .ddr_ready,
      .off,
      .fail,
      .con_v,
      .con_d
  );

  lv_soc_boot #(
      .KB  (BOOT_KB),
      .INIT(BOOT_INIT)
  ) u_boot (
      .clk,
      .rst_n(por_n),
      .req  (s_req[S_BOOT]),
      .rsp  (s_rsp[S_BOOT])
  );

  lv_soc_io #(
      .MHZ      (MHZ),
      .UART_BASE(UART_BASE)
  ) u_io (
      .clk,
      .por_n,
      .rst_n(dev_rst_n),
      .req  (s_req[S_IO]),
      .rsp  (s_rsp[S_IO]),
      .ddr_ready,
      .mtime,
      .msip,
      .mtip,
      .meip,
      .seip,
      .reboot,
      .off,
      .fail,
      .start,
      .start_clr,
      .con_v,
      .con_d,
      .uart_rxd,
      .uart_txd
  );
endmodule
