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
// lv_decode.sv : decoder for one instruction (combinational)
//
// Turns an instruction into a micro-op (dec_t in lv_pkg): functional unit and operation, source and
// destination registers, immediate value, and what the pipeline has to know in advance, for example
// that the instruction needs a rename checkpoint (snap) or that everything behind it has to be
// fetched again (flush).  Stage D has one decoder for each instruction of a group (see
// lv_frontend).
//
// What is legal also depends on the state of the machine: privilege mode, FPU switched off,
// rounding mode, the bits TVM, TW and TSR, and the permissions for cache-block operations (cbe).
// Every write to this state flushes the pipeline, so it does not change while an instruction is on
// its way.  An illegal instruction becomes a micro-op without a unit that carries the exception.
// Whether a CSR exists and may be accessed is checked later, in lv_csr.
//
//   lv_decode_32  an instruction of 32 bits.  d has the fields as if it were legal
//   lv_decode     an instruction as it was fetched.  It has two of the others, for the expanded
//                 instruction and for the fetched one, see there
// ============================================================================
module lv_decode_32
  import lv_pkg::*;
(
    input  logic [31:0] i,
    // current machine state (stable: every write to it flushes the pipeline)
    input  logic [ 1:0] prv,
    input  logic        fs_off,
    input  logic [ 2:0] frm,
    input  logic        tvm,
    tw,
    tsr,
    input  cbe_t        cbe,
    output dec_t        d,
    output logic        ill
);
  logic [6:0] opc, f7;
  logic [2:0] f3;
  logic [4:0] rs1, rs2, rd;
  assign opc = i[6:0];
  assign f3  = i[14:12];
  assign f7  = i[31:25];
  assign rs1 = i[19:15];
  assign rs2 = i[24:20];
  assign rd  = i[11:7];

  logic [31:0] immi, imms, immb, immu, immj;
  assign immi = {{20{i[31]}}, i[31:20]};
  assign imms = {{20{i[31]}}, i[31:25], i[11:7]};
  assign immb = {{20{i[31]}}, i[7], i[30:25], i[11:8], 1'b0};
  assign immu = {i[31:12], 12'b0};
  assign immj = {{12{i[31]}}, i[19:12], i[20], i[30:21], 1'b0};

  logic fp, link1, link5, lrs1;
  logic [2:0] rm_eff;
  logic rm_bad;
  assign rm_eff = (f3 == 3'b111) ? frm : f3;
  assign rm_bad = rm_eff > 3'd4;
  assign link1  = (rd == 5'd1) | (rd == 5'd5);
  assign lrs1   = (rs1 == 5'd1) | (rs1 == 5'd5);
  assign link5  = link1 & lrs1 & (rd != rs1);

  always_comb begin
    d      = '0;
    d.inst = i;
    d.fu   = FU_NONE;
    d.rs1  = rs1;
    d.rs2  = rs2;
    d.rs3  = i[31:27];
    d.rd   = rd;
    d.imm  = immi;
    d.rm   = rm_eff;
    d.fmt  = i[26] ? i[20] : i[25];
    d.fmt2 = i[20];
    d.ty   = BT_COND;
    ill    = 1'b0;
    fp     = 1'b0;

    case (opc)
      // ------------------------------------------------------------------ LUI
      7'h37: begin
        d.fu = FU_ALU;
        d.op = ALU_LUI;
        d.rd_v = 1;
        d.use_imm = 1;
        d.imm = immu;
      end
      // ---------------------------------------------------------------- AUIPC
      7'h17: begin
        d.fu = FU_ALU;
        d.op = ALU_ADD;
        d.rd_v = 1;
        d.use_imm = 1;
        d.use_pc = 1;
        d.imm = immu;
      end
      // ------------------------------------------------------------------ JAL
      7'h6f: begin
        d.fu = FU_ALU;
        d.op = ALU_LINK;
        d.rd_v = 1;
        d.use_pc = 1;
        d.imm = immj;
        d.is_jal = 1;
        d.ty = link1 ? BT_CALL : BT_JUMP;
      end
      // ----------------------------------------------------------------- JALR
      7'h67: begin
        d.fu = FU_BRU;
        d.op = BR_JALR;
        d.rd_v = 1;
        d.rs1_v = 1;
        d.snap = 1;
        d.ty = link5 ? BT_CALL : link1 ? BT_CALL : lrs1 ? BT_RET : BT_JUMP;
        ill = (f3 != 3'd0);
      end
      // --------------------------------------------------------------- BRANCH
      7'h63: begin
        d.fu = FU_BRU;
        d.op = {3'b0, f3};
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.imm = immb;
        d.snap = 1;
        ill = (f3 == 3'd2) | (f3 == 3'd3);
      end
      // ----------------------------------------------------------------- LOAD
      7'h03: begin
        d.fu = FU_LD;
        d.op = {3'b0, f3};
        d.rs1_v = 1;
        d.rd_v = 1;
        ill = (f3 == 3'd7);
      end
      7'h07: begin
        d.fu = FU_LD;
        d.op = {3'b0, f3};
        d.rs1_v = 1;
        d.rd_v = 1;
        d.rd_fp = 1;
        fp = 1;
        ill = (f3 == 3'd0) | f3[2];  // flh, flw, fld
      end
      // ---------------------------------------------------------------- STORE
      7'h23: begin
        d.fu = FU_ST;
        d.op = {3'b0, f3};
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.imm = imms;
        ill = f3[2];
      end
      7'h27: begin
        d.fu = FU_ST;
        d.op = {3'b0, f3};
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.rs2_fp = 1;
        d.imm = imms;
        fp = 1;
        ill = (f3 == 3'd0) | f3[2];  // fsh, fsw, fsd
      end
      // --------------------------------------------------------------- OP-IMM
      7'h13: begin
        d.fu = FU_ALU;
        d.rs1_v = 1;
        d.rd_v = 1;
        d.use_imm = 1;
        case (f3)
          3'd0: d.op = ALU_ADD;
          3'd2: d.op = ALU_SLT;
          3'd3: d.op = ALU_SLTU;
          3'd4: d.op = ALU_XOR;
          3'd6: d.op = ALU_OR;
          3'd7: d.op = ALU_AND;
          3'd1: begin
            case (i[31:26])
              6'b000000: d.op = ALU_SLL;
              6'b010010: d.op = ALU_BCLR;
              6'b011010: d.op = ALU_BINV;
              6'b001010: d.op = ALU_BSET;
              6'b011000: begin
                case (i[25:20])
                  6'd0: d.op = ALU_CLZ;
                  6'd1: d.op = ALU_CTZ;
                  6'd2: begin
                    d.fu = FU_MUL;
                    d.op = MUL_CPOP;
                  end
                  6'd4: d.op = ALU_SEXTB;
                  6'd5: d.op = ALU_SEXTH;
                  default: ill = 1;
                endcase
              end
              default:   ill = 1;
            endcase
          end
          default: begin  // 5
            case (i[31:26])
              6'b000000: d.op = ALU_SRL;
              6'b010000: d.op = ALU_SRA;
              6'b010010: d.op = ALU_BEXT;
              6'b011000: d.op = ALU_ROR;
              6'b001010: begin
                d.op = ALU_ORCB;
                ill  = (i[25:20] != 6'd7);
              end
              6'b011010: begin
                d.op = ALU_REV8;
                ill  = (i[25:20] != 6'd56);
              end
              default:   ill = 1;
            endcase
          end
        endcase
      end
      // ------------------------------------------------------------ OP-IMM-32
      7'h1b: begin
        d.fu = FU_ALU;
        d.rs1_v = 1;
        d.rd_v = 1;
        d.use_imm = 1;
        d.w = 1;
        case (f3)
          3'd0:    d.op = ALU_ADD;
          3'd1: begin
            if (f7 == 7'b0000000) d.op = ALU_SLL;
            else if (i[31:26] == 6'b000010) begin
              d.op = ALU_SLLIUW;
              d.w  = 0;
            end else if (f7 == 7'b0110000) begin
              case (rs2)
                5'd0: d.op = ALU_CLZ;
                5'd1: d.op = ALU_CTZ;
                5'd2: begin
                  d.fu = FU_MUL;
                  d.op = MUL_CPOP;
                end
                default: ill = 1;
              endcase
            end else ill = 1;
          end
          3'd5: begin
            case (f7)
              7'b0000000: d.op = ALU_SRL;
              7'b0100000: d.op = ALU_SRA;
              7'b0110000: d.op = ALU_ROR;
              default: ill = 1;
            endcase
          end
          default: ill = 1;
        endcase
      end
      // ------------------------------------------------------------------- OP
      7'h33: begin
        d.fu = FU_ALU;
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.rd_v = 1;
        case ({
          f7, f3
        })
          {7'b0000000, 3'd0} : d.op = ALU_ADD;
          {7'b0100000, 3'd0} : d.op = ALU_SUB;
          {7'b0000000, 3'd1} : d.op = ALU_SLL;
          {7'b0000000, 3'd2} : d.op = ALU_SLT;
          {7'b0000000, 3'd3} : d.op = ALU_SLTU;
          {7'b0000000, 3'd4} : d.op = ALU_XOR;
          {7'b0000000, 3'd5} : d.op = ALU_SRL;
          {7'b0100000, 3'd5} : d.op = ALU_SRA;
          {7'b0000000, 3'd6} : d.op = ALU_OR;
          {7'b0000000, 3'd7} : d.op = ALU_AND;
          {7'b0010000, 3'd2} : d.op = ALU_SH1ADD;
          {7'b0010000, 3'd4} : d.op = ALU_SH2ADD;
          {7'b0010000, 3'd6} : d.op = ALU_SH3ADD;
          {7'b0100000, 3'd7} : d.op = ALU_ANDN;
          {7'b0100000, 3'd6} : d.op = ALU_ORN;
          {7'b0100000, 3'd4} : d.op = ALU_XNOR;
          {7'b0000101, 3'd4} : d.op = ALU_MIN;
          {7'b0000101, 3'd5} : d.op = ALU_MINU;
          {7'b0000101, 3'd6} : d.op = ALU_MAX;
          {7'b0000101, 3'd7} : d.op = ALU_MAXU;
          {7'b0110000, 3'd1} : d.op = ALU_ROL;
          {7'b0110000, 3'd5} : d.op = ALU_ROR;
          {7'b0100100, 3'd1} : d.op = ALU_BCLR;
          {7'b0100100, 3'd5} : d.op = ALU_BEXT;
          {7'b0110100, 3'd1} : d.op = ALU_BINV;
          {7'b0010100, 3'd1} : d.op = ALU_BSET;
          {7'b0000111, 3'd5} : d.op = ALU_CZEQZ;
          {7'b0000111, 3'd7} : d.op = ALU_CZNEZ;
          default: begin
            if (f7 == 7'b0000001) begin
              d.fu = f3[2] ? FU_DIV : FU_MUL;
              d.op = {3'b0, f3};
            end else ill = 1;
          end
        endcase
      end
      // ---------------------------------------------------------------- OP-32
      7'h3b: begin
        d.fu = FU_ALU;
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.rd_v = 1;
        d.w = 1;
        case ({
          f7, f3
        })
          {7'b0000000, 3'd0} : d.op = ALU_ADD;
          {7'b0100000, 3'd0} : d.op = ALU_SUB;
          {7'b0000000, 3'd1} : d.op = ALU_SLL;
          {7'b0000000, 3'd5} : d.op = ALU_SRL;
          {7'b0100000, 3'd5} : d.op = ALU_SRA;
          {7'b0110000, 3'd1} : d.op = ALU_ROL;
          {7'b0110000, 3'd5} : d.op = ALU_ROR;
          {
            7'b0000100, 3'd0
          } : begin
            d.op = ALU_ADDUW;
            d.w  = 0;
          end
          {
            7'b0010000, 3'd2
          } : begin
            d.op = ALU_SH1ADDUW;
            d.w  = 0;
          end
          {
            7'b0010000, 3'd4
          } : begin
            d.op = ALU_SH2ADDUW;
            d.w  = 0;
          end
          {
            7'b0010000, 3'd6
          } : begin
            d.op = ALU_SH3ADDUW;
            d.w  = 0;
          end
          {
            7'b0000100, 3'd4
          } : begin
            d.op = ALU_ZEXTH;
            d.w = 0;
            d.rs2_v = 0;
            ill = (rs2 != 5'd0);
          end
          default: begin
            if (f7 == 7'b0000001 && (f3 == 3'd0 || f3[2])) begin
              d.fu = f3[2] ? FU_DIV : FU_MUL;
              d.op = {3'b0, f3};
            end else ill = 1;
          end
        endcase
      end
      // ------------------------------------------------------------- MISC-MEM
      7'h0f: begin
        case (f3)
          3'd0: d.fu = FU_FENCE;
          3'd1: begin
            d.fu = FU_SYS;
            d.op = SYS_FENCEI;
            d.flush = 1;
          end
          3'd2: begin
            d.fu = FU_AMO;
            d.rs1_v = 1;
            d.imm = '0;
            d.op = i[22] ? {1'b0, CBO_ZERO} : {1'b0, 3'b001, ~i[20], i[20] | i[21] | cbe.fl};
            case (i[31:20])
              12'd0: ill = ~cbe.iv;  // cbo.inval
              12'd1, 12'd2: ill = ~cbe.cf;  // cbo.clean, cbo.flush
              12'd4: ill = ~cbe.ze;  // cbo.zero
              default: ill = 1;
            endcase
            if (rd != 5'd0) ill = 1;
          end
          default: ill = 1;
        endcase
      end
      // --------------------------------------------------------------- SYSTEM
      7'h73: begin
        if (f3 == 3'd0) begin
          case (i[31:20])
            12'h000: begin
              d.exc   = 1;
              d.cause = (prv == PRV_U) ? EXC_UCALL : (prv == PRV_S) ? EXC_SCALL : EXC_MCALL;
            end
            12'h001: begin
              d.exc   = 1;
              d.cause = EXC_BREAK;
            end
            12'h102: begin
              d.is_xret = 1;
              d.xret_m = 0;
              ill = (prv == PRV_U) | (prv == PRV_S & tsr);
            end
            12'h302: begin
              d.is_xret = 1;
              d.xret_m = 1;
              ill = (prv != PRV_M);
            end
            12'h105: begin
              d.fu = FU_SYS;
              d.op = SYS_WFI;
              d.flush = 1;
              ill = (prv == PRV_U) | (prv == PRV_S & tw);
            end
            // Zawrs: wrs.nto and wrs.sto may end at any time and do so at once, so they never time out either (mstatus.TW).
            // Nobody else writes to the caches of this core, so only an interrupt could end the wait.
            12'h00D, 12'h01D: ;
            // Svinval: a sinval.vma has to have an effect only behind the next sfence.inval.ir, which empties the TLBs for all of
            // them at once.  It also waits for all stores, so sfence.w.inval has nothing to do.
            12'h180: ill = (prv == PRV_U);
            12'h181: begin
              d.fu = FU_SYS;
              d.op = SYS_SFENCE;
              d.flush = 1;
              ill = (prv == PRV_U);
            end
            default: begin
              if (f7 == 7'b0001011) begin
                ill = (prv == PRV_U) | (prv == PRV_S & tvm);
              end else if (f7 == 7'b0001001) begin
                d.fu = FU_SYS;
                d.op = SYS_SFENCE;
                d.flush = 1;
                ill = (prv == PRV_U) | (prv == PRV_S & tvm);
              end else ill = 1;
            end
          endcase
          // only sfence.vma and sinval.vma have a register rs1
          if (rd != 5'd0 || ({f7[6:2], f7[0]} != 6'b000101 && rs1 != 5'd0)) ill = 1;
        end else if (f3 == 3'd4) begin
          // Zimop: mop.r.n and mop.rr.n write zero.  The result does not depend on rs1 and rs2, also not for the memory order.
          d.fu = FU_ALU;
          d.op = ALU_LUI;
          d.rd_v = 1;
          d.use_imm = 1;
          d.imm = '0;
          ill = ~i[31] | (|i[29:28]) | (~i[25] & (i[24:22] != 3'b111));
        end else begin
          d.fu      = FU_CSR;
          d.op      = {3'b0, f3};
          d.rs1_v   = ~f3[2];
          d.rd_v    = 1;
          d.imm     = {15'b0, rs1, i[31:20]};
          d.use_imm = f3[2];
          d.flush   = ~(f3[1] & (rs1 == 5'd0));  // csrr has no side effect
        end
      end
      // ------------------------------------------------------------------ AMO
      7'h2f: begin
        d.fu = FU_AMO;
        d.op = {1'b0, i[31:27]};
        d.rs1_v = 1;
        d.rs2_v = (i[31:27] != AMO_LR);
        d.rd_v = 1;
        d.w = (f3 == 3'd2);
        d.imm = '0;
        ill = (f3 != 3'd2) & (f3 != 3'd3);
        case (i[31:27])
          AMO_ADD, AMO_SWAP, AMO_SC, AMO_XOR, AMO_OR, AMO_AND, AMO_MIN, AMO_MAX, AMO_MINU, AMO_MAXU:
          ;
          AMO_LR: if (rs2 != 5'd0) ill = 1;
          default: ill = 1;
        endcase
      end
      // -------------------------------------------------------- FP arithmetic
      7'h43, 7'h47, 7'h4b, 7'h4f: begin
        d.fu = FU_FP;
        fp = 1;
        d.op = (opc == 7'h43) ? FP_MADD : (opc == 7'h47) ? FP_MSUB : (opc == 7'h4b) ? FP_NMSUB : FP_NMADD;
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.rs3_v = 1;
        d.rd_v = 1;
        d.rs1_fp = 1;
        d.rs2_fp = 1;
        d.rd_fp = 1;
        ill = i[26] | rm_bad;
      end
      7'h53: begin
        d.fu = FU_FP;
        fp = 1;
        d.rs1_v = 1;
        d.rs2_v = 1;
        d.rd_v = 1;
        d.rs1_fp = 1;
        d.rs2_fp = 1;
        d.rd_fp = 1;
        ill = i[26];  // half precision has only the conversions and moves below (Zfhmin)
        case (i[31:27])
          5'b00000: begin
            d.op = FP_ADD;
            if (rm_bad) ill = 1;
          end
          5'b00001: begin
            d.op = FP_SUB;
            if (rm_bad) ill = 1;
          end
          5'b00010: begin
            d.op = FP_MUL;
            if (rm_bad) ill = 1;
          end
          5'b00011: begin
            d.op = FP_DIV;
            if (rm_bad) ill = 1;
          end
          5'b01011: begin
            d.op = FP_SQRT;
            d.rs2_v = 0;
            if (rm_bad || rs2 != 5'd0) ill = 1;
          end
          5'b00100: begin
            d.op = (f3 == 3'd0) ? FP_SGNJ : (f3 == 3'd1) ? FP_SGNJN : FP_SGNJX;
            if (f3 > 3'd2) ill = 1;
          end
          5'b00101: begin
            d.op = f3[1] ? (f3[0] ? FP_MAXM : FP_MINM) : f3[0] ? FP_MAX : FP_MIN;
            if (f3 > 3'd3) ill = 1;
          end
          5'b10100: begin
            d.op = f3[2] ? (f3[0] ? FP_LTQ : FP_LEQ) : (f3 == 3'd0) ? FP_LE : (f3 == 3'd1) ? FP_LT : FP_EQ;
            d.rd_fp = 0;
            if (f3 == 3'd3 || f3 > 3'd5) ill = 1;
          end
          5'b11000: begin  // fcvt.{w,wu,l,lu}.fmt, fcvtmod.w.d
            d.op = rs2[3] ? FP_F2MOD : FP_F2W + {4'd0, rs2[1:0]};
            d.rs2_v = 0;
            d.rd_fp = 0;
            if (rs2[3] ? (rs2 != 5'd8 || f3 != 3'd1 || !i[25]) : (rm_bad || rs2[4:2] != 3'd0))
              ill = 1;
          end
          5'b11010: begin  // fcvt.fmt.{w,wu,l,lu}
            d.op = FP_W2F + {4'd0, rs2[1:0]};
            d.rs2_v = 0;
            d.rs1_fp = 0;
            if (rm_bad || rs2[4:2] != 3'd0) ill = 1;
          end
          5'b01000: begin  // fcvt between two of the formats s, d and h, fround, froundnx
            d.op = rs2[2] ? (rs2[0] ? FP_RNDX : FP_RND) : i[26] ? FP_F2H : rs2[1] ? FP_H2F : FP_F2F;
            d.rs2_v = 0;
            ill = rm_bad | (|rs2[4:3]) | (rs2[2] ? (rs2[1] | i[26]) : ((rs2[1:0] == i[26:25]) | (&rs2[1:0]) | (&i[26:25])));
          end
          5'b11100: begin
            d.rs2_v = 0;
            d.rd_fp = 0;
            d.op = (f3 != 3'd0) ? FP_CLASS : i[26] ? FP_MVXH : FP_MVXF;
            ill = (rs2 != 5'd0) | (f3 > 3'd1) | (i[26] & (i[25] | f3[0]));
          end
          5'b11110: begin
            d.rs2_v = 0;
            d.rs1_fp = 0;
            d.op = i[26] ? FP_MVHX : FP_MVFX;
            if (rs2[0]) begin  // fli: rs1 is the number of the constant
              d.op = FP_LI + {4'd0, rs1[4:3]};
              d.rm = rs1[2:0];
              d.rs1_v = 0;
            end
            ill = (rs2[4:1] != 4'd0) | (f3 != 3'd0) | (i[26] & (i[25] | rs2[0]));
          end
          default: ill = 1;
        endcase
      end
      default: ill = 1;
    endcase

    if (fp & fs_off) ill = 1;

    // writes to x0 have no destination
    if (d.rd == 5'd0 && !d.rd_fp) d.rd_v = 0;
    // x0 sources are always ready and never renamed
    if (d.rs1 == 5'd0 && !d.rs1_fp) d.rs1_v = 0;
    if (d.rs2 == 5'd0 && !d.rs2_fp) d.rs2_v = 0;
    if (!d.rs1_v) begin
      d.rs1 = '0;
      d.rs1_fp = 0;
    end
    if (!d.rs2_v) begin
      d.rs2 = '0;
      d.rs2_fp = 0;
    end
  end
endmodule

// ============================================================================
// Decoder for an instruction as it was fetched, in c.  i is the same with 32 bits (lv_rvc.sv), late and without meaning if
// rvc_ill is set.  The fields need i.  The rules for legal instructions do not: an instruction of 32 bits is checked as it was
// fetched, and a compressed one is legal, unless rvc_ill is set or it needs the FPU and that is off.
// ============================================================================
module lv_decode
  import lv_pkg::*;
(
    input  logic [31:0] i,
    input  logic [31:0] c,
    input  logic        rvc_ill,
    input  logic        rvc,
    input  logic [ 1:0] prv,
    input  logic        fs_off,
    input  logic [ 2:0] frm,
    input  logic        tvm,
    tw,
    tsr,
    input  cbe_t        cbe,
    output dec_t        d
);
  dec_t di, dc;
  logic ill, ill_i, ill_c, cfp;
  lv_decode_32 u_i (
      .i,
      .prv,
      .fs_off,
      .frm,
      .tvm,
      .tw,
      .tsr,
      .cbe,
      .d  (di),
      .ill(ill_i)
  );
  lv_decode_32 u_c (
      .i  (c),
      .prv,
      .fs_off,
      .frm,
      .tvm,
      .tw,
      .tsr,
      .cbe,
      .d  (dc),
      .ill(ill_c)
  );
  assign cfp = ~c[0] & (c[14:13] == 2'b01);  // c.fld, c.fsd, c.fldsp, c.fsdsp
  assign ill = rvc ? rvc_ill | (cfp & fs_off) : ill_c;

  always_comb begin
    d = di;
    d.rvc = rvc;
    if (ill & rvc) d.inst = {16'd0, c[15:0]};  // for mtval
    if (ill) begin
      d.fu = FU_NONE;
      d.exc = 1;
      d.cause = EXC_ILLEGAL;
      d.rd_v = 0;
      d.rs1_v = 0;
      d.rs2_v = 0;
      d.rs3_v = 0;
      d.snap = 0;
      d.is_jal = 0;
      d.is_xret = 0;
      d.flush = 0;
      d.rd_fp = 0;
      d.rs1_fp = 0;
      d.rs2_fp = 0;
    end
  end
endmodule
