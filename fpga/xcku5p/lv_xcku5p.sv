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
// lv_xcku5p : top level for the Bochen KU5P board (xcku5p-ffvb676-2-i, two x16 DDR4 devices)
//
//     100 MHz -> DDR4 controller -> ui_clk, 333.333 MHz -> MMCM -> clk, MHZ -> core and devices
//                     |  AXI, 128 bits              xpm_fifo_axif             |
//                     +-------------------------------------------------------+
//     DEBUG USB port -> FPGA JTAG -> JTAG to AXI bridge -> lv_soc_load: loads and starts programs
//     Expansion header J7 -> debug module of the core
//
// Contains what depends on the board and the FPGA: clocks, resets, pads, the DDR4 controller and
// the bridge.  The system itself is lv_soc.  The DDR4 controller is Xilinx' DDR4 SDRAM IP
// (ddr4.tcl).  Pins: pins.xdc.
// ============================================================================
module lv_xcku5p
  import lv_soc_pkg::*;
#(
    parameter int          MHZ       = 100,         // clock of the core
    parameter              BOOT_INIT = "boot.mem",
    parameter int unsigned UART_BASE = 1_843_200
) (
    input  wire        c0_sys_clk_p,
    input  wire        c0_sys_clk_n,
    // DDR4
    output wire        c0_ddr4_act_n,
    output wire [16:0] c0_ddr4_adr,
    output wire [ 1:0] c0_ddr4_ba,
    output wire [ 0:0] c0_ddr4_bg,
    output wire [ 0:0] c0_ddr4_cke,
    output wire [ 0:0] c0_ddr4_odt,
    output wire [ 0:0] c0_ddr4_cs_n,
    output wire [ 0:0] c0_ddr4_ck_t,
    output wire [ 0:0] c0_ddr4_ck_c,
    output wire        c0_ddr4_reset_n,
    inout  wire [ 3:0] c0_ddr4_dm_dbi_n,
    inout  wire [31:0] c0_ddr4_dq,
    inout  wire [ 3:0] c0_ddr4_dqs_c,
    inout  wire [ 3:0] c0_ddr4_dqs_t,
    // UART, 3.3 V
    input  wire        uart_rxd,
    output wire        uart_txd,
    // JTAG of the core, 3.3 V; not the JTAG port of the FPGA
    input  wire        jtag_tck,
    input  wire        jtag_tms,
    input  wire        jtag_tdi,
    output wire        jtag_tdo,
    // DDR4 ready, core running (blinks), program ended (blinks on error)
    output wire [ 2:0] led
);
  // ------------------------------------------------------------ clock of the core
  // The 1000/3 MHz UI clock is divided by 4 before the 800-1500 MHz VCO.
  // The multiplier and output divider use eighths. Prefer integer settings.
  function automatic int m8();
    if (MHZ < 10 || MHZ > 250) return 0;
    for (int m = 144; m >= 77; m -= 8)
      if (m * 250 % (24 * MHZ) == 0 && m * 250 / (3 * MHZ) <= 1024) return m;
    for (int m = 144; m >= 77; m--)
      if (m * 250 % (3 * MHZ) == 0 && m * 250 / (3 * MHZ) <= 1024) return m;
    return 0;
  endfunction
  localparam int M8 = m8();
  localparam int O8 = M8 ? M8 * 250 / (3 * MHZ) : 0;
  if (M8 == 0) $error("the MMCM cannot make this clock, try another MHZ");

  wire ui_clk, ui_rst, clk, clk_mmcm, fb, locked;
  MMCME4_BASE #(
      .BANDWIDTH       ("OPTIMIZED"),
      .CLKIN1_PERIOD   (3.000),
      .DIVCLK_DIVIDE   (4),
      .CLKFBOUT_MULT_F (M8 / 8.0),
      .CLKOUT0_DIVIDE_F(O8 / 8.0)
  ) u_mmcm (
      .CLKIN1   (ui_clk),
      .CLKFBIN  (fb),
      .CLKFBOUT (fb),
      .CLKFBOUTB(),
      .CLKOUT0  (clk_mmcm),
      .CLKOUT0B (),
      .CLKOUT1  (),
      .CLKOUT1B (),
      .CLKOUT2  (),
      .CLKOUT2B (),
      .CLKOUT3  (),
      .CLKOUT3B (),
      .CLKOUT4  (),
      .CLKOUT5  (),
      .CLKOUT6  (),
      .LOCKED   (locked),
      .PWRDWN   (1'b0),
      .RST      (ui_rst)
  );
  BUFG u_bufg (
      .I(clk_mmcm),
      .O(clk)
  );

  // ------------------------------------------------------------ resets
  // power-on reset of everything behind the DDR4 controller: starts at once, ends with clk
  (* ASYNC_REG = "TRUE" *) logic [2:0] por_s = '0;
  always_ff @(posedge clk or negedge locked)
    if (!locked) por_s <= '0;
    else por_s <= {por_s[1:0], 1'b1};
  wire por_n = por_s[2];
  logic ddr_aresetn = 1'b0;
  always_ff @(posedge ui_clk) ddr_aresetn <= ~ui_rst;
  wire calib;
  (* ASYNC_REG = "TRUE" *) logic [1:0] calib_s = '0;
  always_ff @(posedge clk) calib_s <= {calib_s[0], calib};

  // ------------------------------------------------------------ system
  axi_req_t req;
  axi_rsp_t rsp;
  ld_req_t ld_req;
  ld_rsp_t ld_rsp;
  wire tdo, tdo_oe, running, off, fail;
  lv_soc #(
      .MHZ      (MHZ),
      .UART_BASE(UART_BASE),
      .BOOT_INIT(BOOT_INIT)
  ) u_soc (
      .clk,
      .por_n,
      .ddr_ready  (calib_s[1]),
      .ddr_req    (req),
      .ddr_rsp    (rsp),
      .ld_req,
      .ld_rsp,
      .uart_rxd,
      .uart_txd,
      .jtag_tck,
      .jtag_tms,
      .jtag_tdi,
      .jtag_trst_n(1'b1),
      .jtag_tdo   (tdo),
      .jtag_tdo_oe(tdo_oe),
      .running,
      .off,
      .fail
  );
  assign jtag_tdo = tdo_oe ? tdo : 1'bz;
  logic [26:0] blink = '0;
  always_ff @(posedge clk) blink <= blink + 27'd1;
  assign led = {off & (~fail | blink[24]), running & blink[26], calib_s[1]};

  // ------------------------------------------------------------ loader, on the cable that also configures the FPGA
  jtag_axi_0 u_jtag_axi (
      .aclk         (clk),
      .aresetn      (por_n),
      .m_axi_awid   (),
      .m_axi_awaddr (ld_req.awaddr),
      .m_axi_awlen  (ld_req.awlen),
      .m_axi_awsize (),
      .m_axi_awburst(),
      .m_axi_awlock (),
      .m_axi_awcache(),
      .m_axi_awprot (),
      .m_axi_awqos  (),
      .m_axi_awvalid(ld_req.awvalid),
      .m_axi_awready(ld_rsp.awready),
      .m_axi_wdata  (ld_req.wdata),
      .m_axi_wstrb  (ld_req.wstrb),
      .m_axi_wlast  (ld_req.wlast),
      .m_axi_wvalid (ld_req.wvalid),
      .m_axi_wready (ld_rsp.wready),
      .m_axi_bid    (1'b0),
      .m_axi_bresp  (ld_rsp.bresp),
      .m_axi_bvalid (ld_rsp.bvalid),
      .m_axi_bready (ld_req.bready),
      .m_axi_arid   (),
      .m_axi_araddr (ld_req.araddr),
      .m_axi_arlen  (ld_req.arlen),
      .m_axi_arsize (),
      .m_axi_arburst(),
      .m_axi_arlock (),
      .m_axi_arcache(),
      .m_axi_arprot (),
      .m_axi_arqos  (),
      .m_axi_arvalid(ld_req.arvalid),
      .m_axi_arready(ld_rsp.arready),
      .m_axi_rid    (1'b0),
      .m_axi_rdata  (ld_rsp.rdata),
      .m_axi_rresp  (ld_rsp.rresp),
      .m_axi_rlast  (ld_rsp.rlast),
      .m_axi_rvalid (ld_rsp.rvalid),
      .m_axi_rready (ld_req.rready)
  );

  // ------------------------------------------------------------ from clk to ui_clk
  axi_req_t mq;
  axi_rsp_t ms;
  wire [31:0] araddr, awaddr;
  xpm_fifo_axif #(
      .AXI_ID_WIDTH         (IDW),
      .AXI_ADDR_WIDTH       (32),
      .AXI_DATA_WIDTH       (DW),
      .CLOCKING_MODE        ("independent_clock"),
      .CDC_SYNC_STAGES      (2),
      .FIFO_MEMORY_TYPE_WACH("lutram"),
      .FIFO_MEMORY_TYPE_WDCH("lutram"),
      .FIFO_MEMORY_TYPE_WRCH("lutram"),
      .FIFO_MEMORY_TYPE_RACH("lutram"),
      .FIFO_MEMORY_TYPE_RDCH("lutram"),
      .FIFO_DEPTH_WACH      (16),
      .FIFO_DEPTH_WDCH      (32),
      .FIFO_DEPTH_WRCH      (16),
      .FIFO_DEPTH_RACH      (16),
      .FIFO_DEPTH_RDCH      (32),
      .USE_ADV_FEATURES_WDCH("1000"),
      .USE_ADV_FEATURES_RDCH("1000")
  ) u_cdc (
      .s_aclk            (clk),
      .m_aclk            (ui_clk),
      .s_aresetn         (por_n),
      .s_axi_awid        (req.aw.id),
      .s_axi_awaddr      (req.aw.addr[31:0]),
      .s_axi_awlen       (req.aw.len),
      .s_axi_awsize      (req.aw.size),
      .s_axi_awburst     (req.aw.burst),
      .s_axi_awlock      (2'd0),
      .s_axi_awcache     (4'd3),
      .s_axi_awprot      (3'd0),
      .s_axi_awqos       (4'd0),
      .s_axi_awregion    (4'd0),
      .s_axi_awuser      (1'b0),
      .s_axi_awvalid     (req.awvalid),
      .s_axi_awready     (rsp.awready),
      .s_axi_wdata       (req.w.data),
      .s_axi_wstrb       (req.w.strb),
      .s_axi_wlast       (req.w.last),
      .s_axi_wuser       (1'b0),
      .s_axi_wvalid      (req.wvalid),
      .s_axi_wready      (rsp.wready),
      .s_axi_bid         (rsp.b.id),
      .s_axi_bresp       (rsp.b.resp),
      .s_axi_buser       (),
      .s_axi_bvalid      (rsp.bvalid),
      .s_axi_bready      (req.bready),
      .s_axi_arid        (req.ar.id),
      .s_axi_araddr      (req.ar.addr[31:0]),
      .s_axi_arlen       (req.ar.len),
      .s_axi_arsize      (req.ar.size),
      .s_axi_arburst     (req.ar.burst),
      .s_axi_arlock      (2'd0),
      .s_axi_arcache     (4'd3),
      .s_axi_arprot      (3'd0),
      .s_axi_arqos       (4'd0),
      .s_axi_arregion    (4'd0),
      .s_axi_aruser      (1'b0),
      .s_axi_arvalid     (req.arvalid),
      .s_axi_arready     (rsp.arready),
      .s_axi_rid         (rsp.r.id),
      .s_axi_rdata       (rsp.r.data),
      .s_axi_rresp       (rsp.r.resp),
      .s_axi_rlast       (rsp.r.last),
      .s_axi_ruser       (),
      .s_axi_rvalid      (rsp.rvalid),
      .s_axi_rready      (req.rready),
      .m_axi_awid        (mq.aw.id),
      .m_axi_awaddr      (awaddr),
      .m_axi_awlen       (mq.aw.len),
      .m_axi_awsize      (mq.aw.size),
      .m_axi_awburst     (mq.aw.burst),
      .m_axi_awlock      (),
      .m_axi_awcache     (),
      .m_axi_awprot      (),
      .m_axi_awqos       (),
      .m_axi_awregion    (),
      .m_axi_awuser      (),
      .m_axi_awvalid     (mq.awvalid),
      .m_axi_awready     (ms.awready),
      .m_axi_wdata       (mq.w.data),
      .m_axi_wstrb       (mq.w.strb),
      .m_axi_wlast       (mq.w.last),
      .m_axi_wuser       (),
      .m_axi_wvalid      (mq.wvalid),
      .m_axi_wready      (ms.wready),
      .m_axi_bid         (ms.b.id),
      .m_axi_bresp       (ms.b.resp),
      .m_axi_buser       (1'b0),
      .m_axi_bvalid      (ms.bvalid),
      .m_axi_bready      (mq.bready),
      .m_axi_arid        (mq.ar.id),
      .m_axi_araddr      (araddr),
      .m_axi_arlen       (mq.ar.len),
      .m_axi_arsize      (mq.ar.size),
      .m_axi_arburst     (mq.ar.burst),
      .m_axi_arlock      (),
      .m_axi_arcache     (),
      .m_axi_arprot      (),
      .m_axi_arqos       (),
      .m_axi_arregion    (),
      .m_axi_aruser      (),
      .m_axi_arvalid     (mq.arvalid),
      .m_axi_arready     (ms.arready),
      .m_axi_rid         (ms.r.id),
      .m_axi_rdata       (ms.r.data),
      .m_axi_rresp       (ms.r.resp),
      .m_axi_rlast       (ms.r.last),
      .m_axi_ruser       (1'b0),
      .m_axi_rvalid      (ms.rvalid),
      .m_axi_rready      (mq.rready),
      .prog_full_wdch    (),
      .prog_empty_wdch   (),
      .wr_data_count_wdch(),
      .rd_data_count_wdch(),
      .prog_full_rdch    (),
      .prog_empty_rdch   (),
      .wr_data_count_rdch(),
      .rd_data_count_rdch(),
      .injectsbiterr_wdch(1'b0),
      .injectdbiterr_wdch(1'b0),
      .sbiterr_wdch      (),
      .dbiterr_wdch      (),
      .injectsbiterr_rdch(1'b0),
      .injectdbiterr_rdch(1'b0),
      .sbiterr_rdch      (),
      .dbiterr_rdch      ()
  );
  assign mq.ar.addr = AW'(araddr);
  assign mq.aw.addr = AW'(awaddr);

  // ------------------------------------------------------------ DDR4
  // The SoC maps 1 GiB from 8000_0000. The vendor DDR4 geometry has 31 address bits.
  ddr4_0 u_ddr4 (
      .sys_rst                (1'b0),
      .c0_sys_clk_p,
      .c0_sys_clk_n,
      .c0_init_calib_complete (calib),
      .dbg_clk                (),
      .dbg_bus                (),
      .c0_ddr4_act_n,
      .c0_ddr4_adr,
      .c0_ddr4_ba,
      .c0_ddr4_bg,
      .c0_ddr4_cke,
      .c0_ddr4_odt,
      .c0_ddr4_cs_n,
      .c0_ddr4_ck_t,
      .c0_ddr4_ck_c,
      .c0_ddr4_reset_n,
      .c0_ddr4_dm_dbi_n,
      .c0_ddr4_dq,
      .c0_ddr4_dqs_c,
      .c0_ddr4_dqs_t,
      .c0_ddr4_ui_clk         (ui_clk),
      .c0_ddr4_ui_clk_sync_rst(ui_rst),
      .c0_ddr4_aresetn        (ddr_aresetn),
      .c0_ddr4_s_axi_awid     (mq.aw.id),
      .c0_ddr4_s_axi_awaddr   ({1'b0, mq.aw.addr[29:0]}),
      .c0_ddr4_s_axi_awlen    (mq.aw.len),
      .c0_ddr4_s_axi_awsize   (mq.aw.size),
      .c0_ddr4_s_axi_awburst  (mq.aw.burst),
      .c0_ddr4_s_axi_awlock   (1'b0),
      .c0_ddr4_s_axi_awcache  (4'd3),
      .c0_ddr4_s_axi_awprot   (3'd0),
      .c0_ddr4_s_axi_awqos    (4'd0),
      .c0_ddr4_s_axi_awvalid  (mq.awvalid),
      .c0_ddr4_s_axi_awready  (ms.awready),
      .c0_ddr4_s_axi_wdata    (mq.w.data),
      .c0_ddr4_s_axi_wstrb    (mq.w.strb),
      .c0_ddr4_s_axi_wlast    (mq.w.last),
      .c0_ddr4_s_axi_wvalid   (mq.wvalid),
      .c0_ddr4_s_axi_wready   (ms.wready),
      .c0_ddr4_s_axi_bready   (mq.bready),
      .c0_ddr4_s_axi_bid      (ms.b.id),
      .c0_ddr4_s_axi_bresp    (ms.b.resp),
      .c0_ddr4_s_axi_bvalid   (ms.bvalid),
      .c0_ddr4_s_axi_arid     (mq.ar.id),
      .c0_ddr4_s_axi_araddr   ({1'b0, mq.ar.addr[29:0]}),
      .c0_ddr4_s_axi_arlen    (mq.ar.len),
      .c0_ddr4_s_axi_arsize   (mq.ar.size),
      .c0_ddr4_s_axi_arburst  (mq.ar.burst),
      .c0_ddr4_s_axi_arlock   (1'b0),
      .c0_ddr4_s_axi_arcache  (4'd3),
      .c0_ddr4_s_axi_arprot   (3'd0),
      .c0_ddr4_s_axi_arqos    (4'd0),
      .c0_ddr4_s_axi_arvalid  (mq.arvalid),
      .c0_ddr4_s_axi_arready  (ms.arready),
      .c0_ddr4_s_axi_rready   (mq.rready),
      .c0_ddr4_s_axi_rid      (ms.r.id),
      .c0_ddr4_s_axi_rdata    (ms.r.data),
      .c0_ddr4_s_axi_rresp    (ms.r.resp),
      .c0_ddr4_s_axi_rlast    (ms.r.last),
      .c0_ddr4_s_axi_rvalid   (ms.rvalid)
  );
endmodule
