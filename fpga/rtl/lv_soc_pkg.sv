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
// lv_soc_pkg : address map and bus types of the FPGA system
//
// The map is the one of the simulator (sim/tb.cpp), so the same programs run on both.  Only the
// boot memory and the information registers are new.
//
//     0010_0000  test finisher: 5555 power off, 3333 failed, 7777 reset
//     0010_1000  information: +0 bit 0 DDR4 is ready, +4 core clock in MHz, +8 instructions per
//                cycle
//     0010_1020  program to start, 4 x 8 bytes, from lv_soc_load: address, a1, zeros from, length.
//                A write to the first clears it
//     0200_0000  CLINT
//     0C00_0000  PLIC, the UART is source 10
//     1000_0000  UART, 16550
//     8000_0000  DDR4, 1 GiB
//     C000_0000  boot memory (block RAM).  The core fetches from cacheable memory only, so it
//                stands right behind the DDR4
//
// axi_req_t and axi_rsp_t have all signals of an AXI4 port with 128 bits, one structure for each
// direction.
// ============================================================================
package lv_soc_pkg;
  localparam int unsigned AW = lv_pkg::PAW, DW = lv_pkg::AXI_DW, IDW = lv_pkg::AXI_IDW;

  localparam logic [AW-1:0] DDR_BASE = 40'h00_8000_0000;
  localparam logic [AW-1:0] BOOT_BASE = 40'h00_C000_0000;

  // slaves of the bus
  localparam int unsigned NS = 3;
  localparam logic [1:0] S_DDR = 2'd0, S_BOOT = 2'd1, S_IO = 2'd2;
  function automatic logic [1:0] slave_of(input logic [AW-1:0] a);
    return (a < DDR_BASE) ? S_IO : (a < BOOT_BASE) ? S_DDR : S_BOOT;
  endfunction

  // AXI4: address, write data, read data, write response
  typedef struct packed {
    logic [ AW-1:0] addr;
    logic [IDW-1:0] id;
    logic [    7:0] len;
    logic [    2:0] size;
    logic [    1:0] burst;
  } ax_t;
  typedef struct packed {
    logic [DW-1:0]   data;
    logic [DW/8-1:0] strb;
    logic            last;
  } w_t;
  typedef struct packed {
    logic [ DW-1:0] data;
    logic [IDW-1:0] id;
    logic [    1:0] resp;
    logic           last;
  } r_t;
  typedef struct packed {
    logic [IDW-1:0] id;
    logic [    1:0] resp;
  } b_t;

  // everything the master drives, everything the slave drives
  typedef struct packed {
    logic arvalid;
    ax_t  ar;
    logic rready;
    logic awvalid;
    ax_t  aw;
    logic wvalid;
    w_t   w;
    logic bready;
  } axi_req_t;
  typedef struct packed {
    logic arready;
    logic rvalid;
    r_t   r;
    logic awready;
    logic wready;
    logic bvalid;
    b_t   b;
  } axi_rsp_t;

  // the port of lv_soc_load: 64 bits, bursts with rising addresses, one at a time
  typedef struct packed {
    logic        awvalid;
    logic [31:0] awaddr;
    logic [ 7:0] awlen;
    logic        wvalid;
    logic [63:0] wdata;
    logic [ 7:0] wstrb;
    logic        wlast;
    logic        bready;
    logic        arvalid;
    logic [31:0] araddr;
    logic [ 7:0] arlen;
    logic        rready;
  } ld_req_t;
  typedef struct packed {
    logic        awready;
    logic        wready;
    logic        bvalid;
    logic [ 1:0] bresp;
    logic        arready;
    logic        rvalid;
    logic [63:0] rdata;
    logic [ 1:0] rresp;
    logic        rlast;
  } ld_rsp_t;
endpackage
