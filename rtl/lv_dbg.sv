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
// lv_dbg : debugging over JTAG: test access port, debug transport and debug module
// (RISC-V External Debug Support 1.0, one hart)
//
// lv_top has it next to the core; dbg_req_t and dbg_rsp_t in lv_pkg are the signals between them.
//
// JTAG is sampled with the core clock, so the chip has a single clock.  TDO changes up to four core
// clocks after the falling edge of TCK: the low phase of TCK has to be longer than that by the
// delay of pads, cable and probe, for example with a TCK of a twentieth of the core clock.  The
// high phase needs four core clocks as well.  The system may stop the clock only while clk_req is
// low.  An edge of TCK raises it without the clock.  The reset rst_n belongs to this module alone.
// It must stay inactive while ndmreset resets the core and the system.
//
// Registers of the hart are read and written by short programs of ordinary instructions, which the
// front end of the halted core fetches from here (dbg_req_t.prog) instead of the cache:
//     slot  0- 3   access to the register; x8 is saved in the CSR DTMP and restored in slot 3
//           4- 7   ebreak, or nop if the program buffer follows
//           8-11   program buffer
//          12-15   ebreak (added by the front end)
// The CSR DDATA is the data register of the debug module.  Memory is accessed with the program
// buffer.
// ============================================================================
module lv_dbg
  import lv_pkg::*;
#(
    parameter logic [31:0] IDCODE = 32'h1646_4001  // version 1, part 6464, no manufacturer
) (
    input  logic     clk,
    input  logic     rst_n,       // power-on reset of this module
    input  logic     core_rst_n,  // reset of the core, only observed
    input  logic     tck,
    tms,
    tdi,
    trst_n,
    output logic     tdo,
    tdo_oe,
    output logic     ndmreset,    // resets everything but this module
    output logic     clk_req,     // the clock is needed; not synchronous to it
    output dbg_req_t req,
    input  dbg_rsp_t rsp
);
  // ------------------------------------------------------------------ inputs
  logic [1:0] pr, cr, tr;
  logic [2:0] ck;
  logic [1:0] ms, di;
  logic rn, in_rst;
  always_ff @(posedge clk) begin
    pr <= {pr[0], rst_n};
    cr <= {cr[0], core_rst_n};
    tr <= {tr[0], trst_n};
    ck <= {ck[1:0], tck};
    ms <= {ms[0], tms};
    di <= {di[0], tdi};
  end
  assign rn     = pr[1];  // synchronous reset: no second reset tree
  assign in_rst = ~cr[1];
  logic tck_r, tck_f;  // edges; TMS and TDI have been stable for a while then
  assign tck_r = ck[1] & ~ck[2];
  assign tck_f = ~ck[1] & ck[2];

  // -------------------------------------------------------- test access port
  typedef enum logic [3:0] {
    TLR,
    RTI,
    SEL_DR,
    CAP_DR,
    SH_DR,
    EX1_DR,
    PAU_DR,
    EX2_DR,
    UPD_DR,
    SEL_IR,
    CAP_IR,
    SH_IR,
    EX1_IR,
    PAU_IR,
    EX2_IR,
    UPD_IR
  } tap_e;
  tap_e tap, tap_n;
  always_comb
    case (tap)
      TLR:    tap_n = ms[1] ? TLR    : RTI;
      RTI:    tap_n = ms[1] ? SEL_DR : RTI;
      SEL_DR: tap_n = ms[1] ? SEL_IR : CAP_DR;
      CAP_DR: tap_n = ms[1] ? EX1_DR : SH_DR;
      SH_DR:  tap_n = ms[1] ? EX1_DR : SH_DR;
      EX1_DR: tap_n = ms[1] ? UPD_DR : PAU_DR;
      PAU_DR: tap_n = ms[1] ? EX2_DR : PAU_DR;
      EX2_DR: tap_n = ms[1] ? UPD_DR : SH_DR;
      UPD_DR: tap_n = ms[1] ? SEL_DR : RTI;
      SEL_IR: tap_n = ms[1] ? TLR    : CAP_IR;
      CAP_IR: tap_n = ms[1] ? EX1_IR : SH_IR;
      SH_IR:  tap_n = ms[1] ? EX1_IR : SH_IR;
      EX1_IR: tap_n = ms[1] ? UPD_IR : PAU_IR;
      PAU_IR: tap_n = ms[1] ? EX2_IR : PAU_IR;
      EX2_IR: tap_n = ms[1] ? UPD_IR : SH_IR;
      default: tap_n = ms[1] ? SEL_DR : RTI;
    endcase
  localparam logic [4:0] IR_ID = 5'h01, IR_DTMCS = 5'h10, IR_DMI = 5'h11;
  localparam int unsigned AB = 7;  // address bits of the debug module interface
  localparam int unsigned DMW = AB + 34;
  logic [4:0] ir, irs;
  logic [DMW-1:0] sr;
  logic dm_v, dm_w;  // one access of the debug module, one cycle
  logic [AB-1:0] dm_a;
  logic [31:0] dm_wd, dm_rd, dm_rq;
  always_ff @(posedge clk) begin
    dm_v <= 1'b0;
    if (dm_v) dm_rq <= dm_rd;
    if (!rn || !tr[1]) begin
      tap <= TLR;
      ir <= IR_ID;
      irs <= '0;
      sr <= '0;
      tdo <= 1'b0;
      tdo_oe <= 1'b0;
      dm_a <= '0;
      dm_rq <= '0;
    end else begin
      if (tck_r) begin
        tap <= tap_n;
        case (tap)
          CAP_IR: irs <= 5'b00001;
          SH_IR: irs <= {di[1], irs[4:1]};
          CAP_DR:
          case (ir)
            IR_ID:    sr <= DMW'(IDCODE);
            // version 1, no error is possible: an access is finished long before the next scan
            IR_DTMCS: sr <= DMW'({17'd0, 3'd1, 2'd0, 6'(AB), 4'd1});
            IR_DMI:   sr <= {dm_a, dm_rq, 2'd0};
            default:  sr <= '0;
          endcase
          SH_DR:
          case (ir)
            IR_ID, IR_DTMCS: sr <= DMW'({di[1], sr[31:1]});
            IR_DMI:          sr <= {di[1], sr[DMW-1:1]};
            default:         sr <= DMW'(di[1]);  // bypass
          endcase
          default: ;
        endcase
      end
      if (tck_f) begin
        tdo    <= (tap == SH_IR) ? irs[0] : sr[0];
        tdo_oe <= (tap == SH_IR) | (tap == SH_DR);
        if (tap == TLR) ir <= IR_ID;
        if (tap == UPD_IR) ir <= irs;
        if (tap == UPD_DR && ir == IR_DMI && (^sr[1:0])) begin
          dm_v  <= 1'b1;
          dm_w  <= sr[1];
          dm_a  <= sr[DMW-1-:AB];
          dm_wd <= sr[33:2];
        end
      end
    end
  end

  // ------------------------------------------------------------ debug module
  localparam logic [AB-1:0] A_DATA0 = 7'h04, A_DATA1 = 7'h05, A_CONTROL = 7'h10, A_STATUS = 7'h11, A_HARTINFO = 7'h12,
                            A_ABSCS = 7'h16, A_COMMAND = 7'h17, A_AUTO = 7'h18, A_PB = 7'h20, A_SUM0 = 7'h40;
  localparam logic [2:0] CE_NONE = 3'd0, CE_BUSY = 3'd1, CE_NOSUP = 3'd2, CE_EXC = 3'd3, CE_STATE = 3'd4, CE_OTHER = 3'd7;
  typedef enum logic [2:0] {
    C_IDLE,
    C_CHECK,
    C_GO,
    C_RUN,
    C_FIXGO,
    C_FIX
  } cmd_e;
  cmd_e cst;
  logic active, haltreq, rsthalt, resume, resume_q, resumeack, havereset;
  logic [31:0]       command;
  logic [ 2:0]       cmderr;
  logic [ 1:0][31:0] data;
  logic [ 3:0][31:0] pb;
  logic [ 1:0]       auto_d;
  logic [ 3:0]       auto_p;
  logic busy, is_d, is_pb;
  assign busy  = cst != C_IDLE;
  assign is_d  = (dm_a == A_DATA0) | (dm_a == A_DATA1);
  assign is_pb = dm_a[AB-1:2] == A_PB[AB-1:2];

  // fields of an access register command
  logic [7:0] c_type;
  logic [2:0] c_size;
  logic c_inc, c_post, c_xfer, c_wr, c_gpr, c_fpr, c_csr, c_ok;
  logic [15:0] c_reg;
  assign {c_type, c_size, c_inc, c_post, c_xfer, c_wr, c_reg} = {command[31:24], command[22:0]};
  assign c_csr = c_reg[15:12] == 4'd0;
  assign c_gpr = c_reg[15:5] == 11'h080;
  assign c_fpr = c_reg[15:5] == 11'h081;
  assign c_ok  = (c_type == 8'd0) & ~c_inc & (~c_xfer | (((c_size == 3'd2) | (c_size == 3'd3)) & (c_csr | c_gpr | c_fpr)));

  // A transfer of 32 bits accesses DDATA once, before the program buffer, which always uses all of it.
  logic half;  // that access is still to come
  always_ff @(posedge clk)
    if (!rn) half <= 1'b0;
    else if (cst == C_GO) half <= c_xfer & (c_size == 3'd2);
    else if (rsp.dacc) half <= 1'b0;

  always_comb begin
    dm_rd = '0;
    case (dm_a)
      A_DATA0: dm_rd = data[0];
      A_DATA1: dm_rd = data[1];
      A_CONTROL: dm_rd = {30'd0, ndmreset, active};
      // bits 24 ndmresetpending, 22 implicit ebreak, 7 authenticated, 5 halt after reset is possible, 3:0 version 1.0
      A_STATUS:
      dm_rd = {
        7'd0,
        ndmreset,
        1'b0,
        1'b1,
        2'd0,
        {2{havereset}},
        {2{resumeack}},
        2'b00,
        {2{in_rst}},
        {2{~in_rst & ~rsp.halted}},
        {2{~in_rst & rsp.halted}},
        1'b1,
        1'b0,
        1'b1,
        1'b0,
        4'd3
      };
      A_HARTINFO: dm_rd = {8'd0, 4'd2, 3'd0, 1'b0, 4'd1, CSR_DDATA};
      A_ABSCS: dm_rd = {3'd0, 5'd4, 11'd0, busy, 1'b0, cmderr, 4'd0, 4'd2};
      A_COMMAND: dm_rd = '0;
      A_AUTO: dm_rd = {12'd0, auto_p, 14'd0, auto_d};
      A_SUM0: dm_rd = {31'd0, ~in_rst & rsp.halted};
      default: if (is_pb) dm_rd = pb[dm_a[1:0]];
    endcase
  end

  always_ff @(posedge clk) begin
    resume   <= 1'b0;
    resume_q <= resume;
    if (!rn) begin
      active <= 1'b0;
      havereset <= 1'b1;
    end else begin
      if (in_rst) havereset <= 1'b1;
      if (dm_v & dm_w & (dm_a == A_CONTROL)) begin
        active <= dm_wd[0];
        if (dm_wd[28] & ~in_rst) havereset <= 1'b0;
      end
    end
    if (!rn || !active) begin
      cst <= C_IDLE;
      ndmreset <= 1'b0;
      haltreq <= 1'b0;
      rsthalt <= 1'b0;
      resumeack <= 1'b0;
      command <= '0;
      cmderr <= CE_NONE;
      data <= '0;
      pb <= '0;
      auto_d <= '0;
      auto_p <= '0;
    end else begin
      if (resume_q) resumeack <= 1'b1;
      // ---- commands
      case (cst)
        C_CHECK:
        if (!c_ok) begin
          cst <= C_IDLE;
          cmderr <= CE_NOSUP;
        end else if (!rsp.halted) begin
          cst <= C_IDLE;
          cmderr <= CE_STATE;
        end else cst <= C_GO;
        C_GO:    cst <= C_RUN;
        C_RUN:
        if (rsp.done) begin
          cst <= C_IDLE;
          if (rsp.exc) begin
            cmderr <= CE_EXC;
            if (!rsp.exc_pb && !c_gpr) cst <= C_FIXGO;  // x8 still has to be restored
          end
        end
        C_FIXGO: cst <= C_FIX;
        C_FIX:   if (rsp.done) cst <= C_IDLE;
        default: ;
      endcase
      if (rsp.dwe) begin
        data[0] <= rsp.dwd[31:0];
        if (!half) data[1] <= rsp.dwd[63:32];
      end
      if (busy & in_rst) begin
        cst <= C_IDLE;
        cmderr <= CE_OTHER;
      end
      // ---- accesses
      if (dm_v) begin
        if (busy) begin
          if (cmderr == CE_NONE && (is_d || is_pb || (dm_w && (dm_a == A_COMMAND || dm_a == A_ABSCS || dm_a == A_AUTO))))
            cmderr <= CE_BUSY;
        end else begin
          if (((is_d & auto_d[dm_a[0]]) | (is_pb & auto_p[dm_a[1:0]])) && cmderr == CE_NONE)
            cst <= C_CHECK;
          if (dm_w) begin
            if (is_d) data[dm_a[0]] <= dm_wd;
            if (is_pb) pb[dm_a[1:0]] <= dm_wd;
            if (dm_a == A_COMMAND && cmderr == CE_NONE) begin
              command <= dm_wd;
              cst <= C_CHECK;
            end
            if (dm_a == A_ABSCS) cmderr <= cmderr & ~dm_wd[10:8];
            if (dm_a == A_AUTO) begin
              auto_d <= dm_wd[1:0];
              auto_p <= dm_wd[19:16];
            end
          end
        end
        if (dm_w && dm_a == A_CONTROL) begin
          haltreq  <= dm_wd[31];
          ndmreset <= dm_wd[1];
          if (dm_wd[3]) rsthalt <= 1'b1;
          else if (dm_wd[2]) rsthalt <= 1'b0;
          if (dm_wd[30] & ~dm_wd[31] & rsp.halted & ~busy) begin
            resume <= 1'b1;
            resumeack <= 1'b0;
          end
        end
      end
    end
  end

  // ------------------------------------------------------- to the core
  // halt after reset: requested from the reset on, until the hart has stopped
  logic rh_pend;
  always_ff @(posedge clk)
    if (!rn || !active || rsp.halted) rh_pend <= 1'b0;
    else if (in_rst & rsthalt) rh_pend <= 1'b1;
  function automatic logic [31:0] csrr(input logic [4:0] rd, input logic [11:0] c);
    return {c, 5'd0, 3'b010, rd, 7'h73};
  endfunction
  function automatic logic [31:0] csrw(input logic [11:0] c, input logic [4:0] rs);
    return {c, rs, 3'b001, 5'd0, 7'h73};
  endfunction
  localparam logic [31:0] NOP = 32'h0000_0013, EBREAK = 32'h0010_0073;
  localparam logic [ 4:0] X8  = 5'd8;
  logic [7:0][31:0] ab;
  always_comb begin
    ab = {8{NOP}};
    if (c_xfer) begin
      if (c_gpr) ab[0] = c_wr ? csrr(c_reg[4:0], CSR_DDATA) : csrw(CSR_DDATA, c_reg[4:0]);
      else begin
        ab[0] = csrw(CSR_DTMP, X8);
        if (c_wr) begin
          ab[1] = csrr(X8, CSR_DDATA);
          ab[2] = c_fpr ? {7'b1111001, 5'd0, X8, 3'b000, c_reg[4:0], 7'h53} :
              csrw(c_reg[11:0], X8);  // fmv.d.x
        end else begin
          ab[1] = c_fpr ? {7'b1110001, 5'd0, c_reg[4:0], 3'b000, X8, 7'h53} :
              csrr(X8, c_reg[11:0]);  // fmv.x.d
          ab[2] = csrw(CSR_DDATA, X8);
        end
        ab[3] = csrr(X8, CSR_DTMP);
      end
    end
    if (~c_post | (cst == C_FIX) | (cst == C_FIXGO)) ab[4] = EBREAK;
  end
  assign req.haltreq = haltreq | rh_pend;
  assign req.rsthalt = rh_pend;
  assign req.resume = resume;
  assign req.go = (cst == C_GO) | (cst == C_FIXGO);
  assign req.go3 = cst == C_FIXGO;
  assign req.prog = {pb, ab};
  assign req.data = {half ? {32{data[0][31] | c_fpr}} : data[1], data[0]};  // a single is NaN-boxed

  // From the first scan on the clock stays on while the test access port is not at rest or a debugger uses the module.  At rest
  // the clock runs until an edge of TCK or TRST has passed the synchronizer.
  assign clk_req = active | ((tap != TLR) & (tap != RTI)) | (tck ^ ck[2]) | (trst_n ^ tr[1]);
endmodule
