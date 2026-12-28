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
// lv_rvc : expander for compressed instructions (combinational)
//
// Turns an instruction of 16 bits (C with the loads and stores of D, Zcb, Zcmop) into the
// instruction of 32 bits that does the same, so that lv_decode only has to know one format.  For a
// reserved encoding ill is set, and x has no meaning.
//
// Stage D has one expander for each instruction of a group (see lv_frontend).  sim/decode compares
// it with Spike for every encoding.
// ============================================================================
module lv_rvc (
    input  logic [15:0] c,
    output logic [31:0] x,
    output logic        ill
);
  localparam logic [6:0] OPI = 7'h13, OPIW = 7'h1b, OPR = 7'h33, OPRW = 7'h3b, LUI = 7'h37,
                         LD = 7'h03, ST = 7'h23, FLD = 7'h07, FST = 7'h27, BR = 7'h63,
                         JAL = 7'h6f, JALR = 7'h67;
  logic [4:0] rd, rs2, rdp, rs1p, rs2p;
  assign rd   = c[11:7];
  assign rs2  = c[6:2];
  assign rs1p = {2'b01, c[9:7]};
  assign rs2p = {2'b01, c[4:2]};
  assign rdp  = rs2p;

  logic [11:0] imm6, lwsp, ldsp, lw, ld, addi4, addi16;
  logic [7:0] swsp, sdsp;
  logic [20:0] jimm;
  logic [12:0] bimm;
  assign imm6   = {{7{c[12]}}, c[6:2]};
  assign lwsp   = {4'b0, c[3:2], c[12], c[6:4], 2'b0};
  assign ldsp   = {3'b0, c[4:2], c[12], c[6:5], 3'b0};
  assign swsp   = {c[8:7], c[12:9], 2'b0};
  assign sdsp   = 8'({c[9:7], c[12:10], 3'b0});
  assign lw     = {5'b0, c[5], c[12:10], c[6], 2'b0};
  assign ld     = {4'b0, c[6:5], c[12:10], 3'b0};
  assign addi4  = {2'b0, c[10:7], c[12:11], c[5], c[6], 2'b0};
  assign addi16 = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'b0};
  assign jimm   = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3], 1'b0};
  assign bimm   = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3], 1'b0};
  logic [11:0] sdspx;
  logic imm0;
  assign imm0  = ({c[12], c[6:2]} == 6'd0);
  assign sdspx = {3'b0, c[9:7], c[12:10], 3'b0};

  always_comb begin
    x   = {16'b0, c};
    ill = 1'b0;
    case ({
      c[1:0], c[15:13]
    })
      // ---------------- quadrant 0
      5'b00_000: begin
        x   = {addi4, 5'd2, 3'b000, rdp, OPI};
        ill = (c[12:5] == 8'd0);
      end
      5'b00_001: x = {ld, rs1p, 3'b011, rdp, FLD};
      5'b00_010: x = {lw, rs1p, 3'b010, rdp, LD};
      5'b00_011: x = {ld, rs1p, 3'b011, rdp, LD};
      5'b00_100: begin  // Zcb: bytes and halfwords, offsets 0 to 3; c[6] of a halfword load chooses c.lh
        case (c[12:10])
          3'b000:  x = {10'd0, c[5], c[6], rs1p, 3'b100, rdp, LD};
          3'b001:  x = {10'd0, c[5], 1'b0, rs1p, ~c[6], 2'b01, rdp, LD};
          3'b010:  x = {7'd0, rs2p, rs1p, 3'b000, 3'd0, c[5], c[6], ST};
          3'b011: begin
            x   = {7'd0, rs2p, rs1p, 3'b001, 3'd0, c[5], 1'b0, ST};
            ill = c[6];
          end
          default: ill = 1'b1;
        endcase
      end
      5'b00_101: x = {ld[11:5], rs2p, rs1p, 3'b011, ld[4:0], FST};
      5'b00_110: x = {lw[11:5], rs2p, rs1p, 3'b010, lw[4:0], ST};
      5'b00_111: x = {ld[11:5], rs2p, rs1p, 3'b011, ld[4:0], ST};
      // ---------------- quadrant 1
      5'b01_000: x = {imm6, rd, 3'b000, rd, OPI};
      5'b01_001: begin
        x   = {imm6, rd, 3'b000, rd, OPIW};
        ill = (rd == 5'd0);
      end
      5'b01_010: x = {imm6, 5'd0, 3'b000, rd, OPI};
      5'b01_011: begin
        if (rd == 5'd2) begin
          x = {addi16, 5'd2, 3'b000, 5'd2, OPI};
        end else begin
          x = {{15{c[12]}}, c[6:2], rd & {5{~imm0}}, LUI};
        end
        ill = imm0 & ~(rd[0] & ~rd[4]);  // Zcmop: c.lui x1, x3 ... x15 with 0 is c.mop.n and writes no register
      end
      5'b01_100: begin
        case (c[11:10])
          2'b00: x = {6'b000000, c[12], c[6:2], rs1p, 3'b101, rs1p, OPI};
          2'b01: x = {6'b010000, c[12], c[6:2], rs1p, 3'b101, rs1p, OPI};
          2'b10: x = {imm6, rs1p, 3'b111, rs1p, OPI};
          default: begin
            case ({
              c[12], c[6:5]
            })
              3'b000: x = {7'b0100000, rs2p, rs1p, 3'b000, rs1p, OPR};
              3'b001: x = {7'b0000000, rs2p, rs1p, 3'b100, rs1p, OPR};
              3'b010: x = {7'b0000000, rs2p, rs1p, 3'b110, rs1p, OPR};
              3'b011: x = {7'b0000000, rs2p, rs1p, 3'b111, rs1p, OPR};
              3'b100: x = {7'b0100000, rs2p, rs1p, 3'b000, rs1p, OPRW};
              3'b101: x = {7'b0000000, rs2p, rs1p, 3'b000, rs1p, OPRW};
              3'b110: x = {7'b0000001, rs2p, rs1p, 3'b000, rs1p, OPR};  // Zcb: c.mul
              default: begin  // Zcb: one operand
                case (c[4:2])
                  3'd0: x = {12'h0ff, rs1p, 3'b111, rs1p, OPI};  // c.zext.b: andi
                  3'd1: x = {12'h604, rs1p, 3'b001, rs1p, OPI};  // c.sext.b
                  3'd2: x = {12'h080, rs1p, 3'b100, rs1p, OPRW};  // c.zext.h
                  3'd3: x = {12'h605, rs1p, 3'b001, rs1p, OPI};  // c.sext.h
                  3'd4: x = {12'h080, rs1p, 3'b000, rs1p, OPRW};  // c.zext.w: add.uw with x0
                  3'd5: x = {12'hfff, rs1p, 3'b100, rs1p, OPI};  // c.not: xori
                  default: ill = 1'b1;
                endcase
              end
            endcase
          end
        endcase
      end
      5'b01_101: x = {jimm[20], jimm[10:1], jimm[11], jimm[19:12], 5'd0, JAL};
      5'b01_110: x = {bimm[12], bimm[10:5], 5'd0, rs1p, 3'b000, bimm[4:1], bimm[11], BR};
      5'b01_111: x = {bimm[12], bimm[10:5], 5'd0, rs1p, 3'b001, bimm[4:1], bimm[11], BR};
      // ---------------- quadrant 2
      5'b10_000: x = {6'b000000, c[12], c[6:2], rd, 3'b001, rd, OPI};
      5'b10_001: x = {ldsp, 5'd2, 3'b011, rd, FLD};
      5'b10_010: begin
        x   = {lwsp, 5'd2, 3'b010, rd, LD};
        ill = (rd == 5'd0);
      end
      5'b10_011: begin
        x   = {ldsp, 5'd2, 3'b011, rd, LD};
        ill = (rd == 5'd0);
      end
      5'b10_100: begin
        if (!c[12]) begin
          if (rs2 == 5'd0) begin
            x   = {12'd0, rd, 3'b000, 5'd0, JALR};
            ill = (rd == 5'd0);
          end else x = {7'd0, rs2, 5'd0, 3'b000, rd, OPR};
        end else begin
          if (rs2 == 5'd0) x = (rd == 5'd0) ? 32'h0010_0073 : {12'd0, rd, 3'b000, 5'd1, JALR};
          else x = {7'd0, rs2, rd, 3'b000, rd, OPR};
        end
      end
      5'b10_101: x = {sdspx[11:5], rs2, 5'd2, 3'b011, sdspx[4:0], FST};
      5'b10_110: x = {4'd0, swsp[7:5], rs2, 5'd2, 3'b010, swsp[4:0], ST};
      5'b10_111: x = {sdspx[11:5], rs2, 5'd2, 3'b011, sdspx[4:0], ST};
      default:   ill = (c[1:0] != 2'b11);
    endcase
  end
  wire unused = &{1'b0, sdsp};
endmodule
