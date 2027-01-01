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
// lv_pkg : parameters, types and shared functions of the Tessara-RV64 core
//
// The core executes RV64GC with the extensions of the profile RVB23 (see docs/architecture.md).  It
// has M, S and U mode and virtual memory with Sv39, and it works out of order.
//
// The width of the core is one parameter, `LV_ISSUE: 1, 2 or 4 instructions are decoded, renamed,
// dispatched and committed per cycle.  Everything else follows from it through by_w(), and most
// sizes can be set on their own as well, e.g. +define+LV_ISSUE=2 +define+LV_ROB_N=32.
// docs/interfaces.md lists all options; lv_core stops the build for most values that are not
// allowed.
//
// Contents, roughly in this order
//   sizes        latencies of the FPU, issue width, addresses, instruction window, front end,
//                caches, TLBs, memory protection, cacheable and device addresses
//   tags         age of instructions, program counters, pipeline kill
//   operations   functional units and their operations, floating-point classes, exceptions
//   prediction   records and hash functions of the branch predictor
//   debugging    signals between the core and lv_dbg
//   memories     contract for the SRAM macros, and the types of the ports sram_* of lv_core
//   micro-ops    decoded and renamed instructions, wakeup and result buses, control signals of the
//                ALU, entries of the issue queues, exception reports
//   others       address translation, entries of the memory protection, AXI4, commit trace
// ============================================================================
// Floating-point latencies (cycles, 2 to 8), one per operation class and format.
// Override on the command line, e.g. +define+LV_FP_LAT_FMA_D=6
`ifndef LV_FP_LAT_FMA_S
`define LV_FP_LAT_FMA_S 4
`endif
`ifndef LV_FP_LAT_FMA_D
`define LV_FP_LAT_FMA_D 5
`endif
`ifndef LV_FP_LAT_CONV_S
`define LV_FP_LAT_CONV_S 3
`endif
`ifndef LV_FP_LAT_CONV_D
`define LV_FP_LAT_CONV_D 3
`endif
`ifndef LV_FP_LAT_MISC_S
`define LV_FP_LAT_MISC_S 2
`endif
`ifndef LV_FP_LAT_MISC_D
`define LV_FP_LAT_MISC_D 2
`endif
`ifndef LV_ISSUE
`define LV_ISSUE 4
`endif
package lv_pkg;

  // --------------------------------------------------------------------------
  // Width
  // --------------------------------------------------------------------------
  localparam int unsigned DW = `LV_ISSUE;        // instructions decoded, renamed, dispatched and committed per cycle
  function automatic int unsigned by_w(input int unsigned w1, input int unsigned w2,
                                       input int unsigned w4);
    return (DW == 1) ? w1 : (DW == 2) ? w2 : w4;
  endfunction
  localparam int unsigned NIQ = DW;  // integer queues, each with an ALU
  localparam int unsigned NBR = by_w(
      1, 1, 2
  );  // branch units: queues 0 .. NBR-1.  Queue 0 also has the CSR and system operations
  localparam int unsigned QMD = by_w(0, 1, 2);  // queue with the multiplier and the divider
  // FP pipes, 1 or 2, each with an issue queue, a result bus and multiply-adders of its own.  Pipe 0 executes everything.  Pipe 1
  // has no conversions, no division and no integer registers, see fp_any.
`ifndef LV_NFP
  `define LV_NFP by_w(1, 1, 2)
`endif
  localparam int unsigned NFP = `LV_NFP;
  localparam int unsigned NSN = by_w(1, 1, 2);  // rename checkpoints per cycle
  localparam int unsigned FSB = by_w(
      1, 1, 2
  );  // 16-byte blocks per fetch, all from one cache line; the arrays have a bank for each
  localparam int unsigned FSW = $clog2(FSB);
  localparam int unsigned PSW = 3 + FSW;  // position of a halfword in a fetch

  // --------------------------------------------------------------------------
  // Address widths.  PCs are kept as 40 bits (39-bit VA + 1 sign/non-canonical
  // bit).  Physical addresses above PAW raise an access fault.
  // --------------------------------------------------------------------------
  localparam int unsigned VAW = 40;
  localparam int unsigned PAW = 40;

  // --------------------------------------------------------------------------
  // Window sizes
  // --------------------------------------------------------------------------
  // 1: an instruction starts as soon as its operands are there.  0: in program order, at most DW in a cycle; one that has to
  // wait holds up all younger ones.  Renaming, load queue and reorder buffer stay, instructions still finish in any order.
`ifndef LV_OOO
  `define LV_OOO 1
`endif
  localparam bit OOO = (`LV_OOO) != 0;
  // Reorder buffer: instructions between dispatch and commit.  Power of two, at least twice the issue width, 4 to 256.
`ifndef LV_ROB_N
  `define LV_ROB_N by_w(32, 64, 128)
`endif
  localparam int unsigned ROB_N = `LV_ROB_N;
  localparam int unsigned ROB_W = $clog2(ROB_N);
`ifndef LV_NPI
  `define LV_NPI by_w(64, 96, 128)
`endif
  localparam int unsigned NPI = `LV_NPI;  // integer physical registers, multiple of 16, at most 128
`ifndef LV_NPF
  `define LV_NPF by_w(64, 64, 96)
`endif
  localparam int unsigned NPF = `LV_NPF;  // FP physical registers
  localparam int unsigned PRW = 7;        // physical register index
  localparam int unsigned TGW = PRW + 1;  // {is_fp, preg}
`ifndef LV_NSNAP
  `define LV_NSNAP by_w(8, 16, 32)
`endif
  localparam int unsigned NSNAP = `LV_NSNAP;      // rename checkpoints
  localparam int unsigned SNW   = $clog2(NSNAP);
`ifndef LV_IQ_INT
  `define LV_IQ_INT 12
`endif
  localparam int unsigned IQ_INT_N = `LV_IQ_INT;  // per integer issue queue
`ifndef LV_IQ_MEM
  `define LV_IQ_MEM by_w(8, 12, 24)
`endif
  localparam int unsigned IQ_MEM_N = `LV_IQ_MEM;
`ifndef LV_IQ_FP
  `define LV_IQ_FP by_w(8, 12, 12)
`endif
  localparam int unsigned IQ_FP_N = `LV_IQ_FP;  // per FP issue queue
  // instructions per cycle that a queue can take
`ifndef LV_IQ_INT_E
  `define LV_IQ_INT_E by_w(1, 2, 1)
`endif
  localparam int unsigned IQ_INT_E = `LV_IQ_INT_E;
`ifndef LV_IQ_MEM_E
  `define LV_IQ_MEM_E by_w(1, 2, 2)
`endif
  localparam int unsigned IQ_MEM_E = `LV_IQ_MEM_E;
`ifndef LV_IQ_FP_E
  `define LV_IQ_FP_E by_w(1, 2, 2)
`endif
  localparam int unsigned IQ_FP_E = `LV_IQ_FP_E;
`ifndef LV_NLP
  `define LV_NLP by_w(1, 2, 2)
`endif
  localparam int unsigned NLP = `LV_NLP;  // load ports, 1 or 2; page walks and replays use port 0
  // 1: store addresses have a port of their own, so that a store starts beside the loads.  0: they use port 0 as well.
  // Not with in-order issue, which starts at most DW instructions in a cycle.  With the port a store can also join an entry of the
  // store buffer that is just being written (WJOIN in lv_dcache.sv).
`ifndef LV_NSP
  `define LV_NSP by_w(0, 0, 1)
`endif
  localparam int unsigned NSP = OOO ? `LV_NSP : 0;
  localparam int unsigned NMP = NLP + NSP;             // memory operations started per cycle
  localparam int unsigned SP  = (NSP != 0) ? NLP : 0;  // the port of the store addresses
`ifndef LV_LQ_N
  `define LV_LQ_N by_w(16, 32, 32)
`endif
  localparam int unsigned LQ_N = `LV_LQ_N;      // power of two
  localparam int unsigned LQ_W = $clog2(LQ_N);
  // Store queue: from dispatch until the store has left for the store buffer, after commit.  Power of two, at least 4 and
  // twice the issue width.
`ifndef LV_SQ_N
  `define LV_SQ_N 16
`endif
  localparam int unsigned SQ_N = `LV_SQ_N;
  localparam int unsigned SQ_W = $clog2(SQ_N);
  // Loads that need the data or the address of a store shortly before them, see "Store-to-load forwarding" in docs/architecture.md.
  // 1: such a load leaves the load queue as soon as the register with the data is announced, or the address is on its way, and meets
  // them in the pipeline.  The data of a store are read from the registers one cycle earlier, a load can take them while they are
  // written into the store queue, and the oldest store that is complete is reported first.
  // 0: the load starts when data and address are in the store queue, which takes six cycles more.
`ifndef LV_FWD_EARLY
  `define LV_FWD_EARLY 1
`endif
  localparam bit FWD_EARLY = (`LV_FWD_EARLY) != 0;
  // Loads that have read too early, before the address of an older store was known: entries of a table with the distance to these
  // stores, a power of two, 8 to 512.  Such a load waits only for stores at these distances.
  // 0: one bit for each of 512 places; such a load waits for the addresses of all older stores.
`ifndef LV_DEP_N
  `define LV_DEP_N by_w(64, 64, 64)
`endif
  localparam bit          DEP_ON = (`LV_DEP_N) != 0;
  localparam int unsigned DEP_N  = DEP_ON ? `LV_DEP_N : 8;
  localparam int unsigned DEP_W  = $clog2(DEP_N);
  // A load whose address looks like that of an older store in the lower 12 bits, but which goes to another page, starts again at once
  // and passes this store.  0: it waits until the store has left the store queue.
`ifndef LV_FWD_SKIP
  `define LV_FWD_SKIP 1
`endif
  localparam bit FWD_SKIP = (`LV_FWD_SKIP) != 0;
  // Store buffer (write buffer in lv_dcache): committed stores on their way into the D-cache, 16 bytes each, stores to the
  // same 16 bytes share an entry.  Power of two, 2 to 64.
  // 0: no store buffer.  Only the register is left through which a store goes to the cache; the next store leaves the store
  // queue when it is written, and nothing is merged.
`ifndef LV_SB_N
  `define LV_SB_N 8
`endif
  localparam bit          SB_ON = (`LV_SB_N) != 0;
  localparam int unsigned WB_N  = SB_ON ? `LV_SB_N : 1;
  localparam int unsigned WB_W  = (WB_N > 1) ? $clog2(WB_N) : 1;

  // --------------------------------------------------------------------------
  // Frontend
  // --------------------------------------------------------------------------
  localparam int unsigned IB_N  = 32 * FSB;                       // instruction buffer halfwords
  localparam int unsigned IB_W  = $clog2(IB_N);
  localparam int unsigned IBM_N = 8;                              // fetches tracked in IB
  localparam int unsigned IBM_W = $clog2(IBM_N);
  // BTB entries of all ways and banks together, power of two, 64 .. 16384.
  // 0: no BTB and none of its memories.  Then nothing is predicted as taken at the fetch.  Decode finds direct jumps, returns, and
  // branches that the direction tables call taken (LV_BR_LATE), the execution everything else.
`ifndef LV_BTB_N
  `define LV_BTB_N by_w(1024, 1024, 2048)
`endif
  localparam bit BTB_ON = (`LV_BTB_N) != 0;
  localparam int unsigned BTB_N    = BTB_ON ? `LV_BTB_N : 64;       // without a BTB only the width of the unused ports
  localparam int unsigned BTB_SETS = BTB_N / (2*FSB); // rows; two ways, one bank for every 16 bytes of a fetch
  localparam int unsigned BTB_IW = $clog2(BTB_SETS);
  localparam int unsigned BTB_TW = 14;  // partial tag
  localparam int unsigned BHT_IW = 11;  // 2^11 rows of 4 counters
  // Global history: two bits for each taken branch or jump, 32 to 256 bits.
`ifndef LV_GHR_W
  `define LV_GHR_W by_w(64, 64, 128)
`endif
  localparam int unsigned GHR_W = `LV_GHR_W;
  // Tagged direction tables (TAGE), 4 to 6, each with a longer part of the history than the one before (tg_len); the last two have
  // the same one if LV_GHR_W is less than 37 (4 tables), 39 (5) or 43 (6).
`ifndef LV_TG_N
  `define LV_TG_N by_w(4, 4, 6)
`endif
  localparam int unsigned TG_N  = `LV_TG_N;
  localparam int unsigned TG_IW = 9;         // 512 entries each
  // Not 0: entries of the tagged tables that have been useful lose this mark after a time, all together, and a wrong prediction
  // gets two entries if there is room.  The number, 1 to 8, is the weight of a wrong prediction that finds no room: with more of it
  // the tables forget sooner.  0: the mark stays, and every fourth prediction that finds no room takes an entry by force.
`ifndef LV_TG_AGE
  `define LV_TG_AGE 4
`endif
  localparam int unsigned TG_WT  = `LV_TG_AGE;
  localparam bit          TG_AGE = TG_WT != 0;
  localparam int unsigned TG_UW  = TG_AGE ? 2 : 1;
  localparam int unsigned TG_TW  = 10 - TG_UW;      // partial tag: an entry has 16 bits
  // 1: a branch that the BTB does not know is followed from the decode stage on if the direction tables call it taken.
`ifndef LV_BR_LATE
  `define LV_BR_LATE 1
`endif
  localparam bit BR_LATE = (`LV_BR_LATE) != 0;
  // 1: branches train the direction tables in program order, when all older branches are resolved.  Then none does behind a
  // mispredicted one, but one behind an instruction that traps can.  0: each when it is resolved.
`ifndef LV_TRN_ORD
  `define LV_TRN_ORD 1
`endif
  localparam bit TRN_ORD = (`LV_TRN_ORD) != 0;
  // A branch trains with the counters that were read at its prediction, and older branches may have changed them since.  So the last
  // writes, this many, are remembered, and their values take the place of the old ones.  0: all branches of a short loop that are in
  // flight together count as one.
`ifndef LV_TRN_LAST
  `define LV_TRN_LAST 2
`endif
  localparam int unsigned TRN_LAST = `LV_TRN_LAST;
`ifndef LV_NB_N
  `define LV_NB_N 64
`endif
  localparam int unsigned NB_N  = `LV_NB_N;       // next-block table, power of two
  localparam int unsigned NB_W  = $clog2(NB_N);
  localparam int unsigned NB_TW = 10;             // partial tag
  localparam int unsigned NB_LW = 20;             // target bits
  localparam int unsigned RAS_N = 16;
  localparam int unsigned RAS_W = $clog2(RAS_N);
  // 1: there is a second stack with the return addresses of the calls that have retired.  A trap, a CSR write and everything else that
  // starts the pipeline again takes the contents from it.  0: only the position, and calls that were fetched ahead have written over
  // the addresses.
`ifndef LV_RAS_COPY
  `define LV_RAS_COPY 1
`endif
  localparam bit RAS_COPY = (`LV_RAS_COPY) != 0;

  // --------------------------------------------------------------------------
  // L1 caches: VIPT, 4 KiB per way, 64-byte lines
  // --------------------------------------------------------------------------
  localparam int unsigned LINE_B = 64;
`ifndef LV_IC_WAYS
  `define LV_IC_WAYS 8
`endif
`ifndef LV_DC_WAYS
  `define LV_DC_WAYS by_w(4, 4, 8)
`endif
  localparam int unsigned IC_WAYS = `LV_IC_WAYS;  // power of two; 4 KiB each
  localparam int unsigned DC_WAYS = `LV_DC_WAYS;  // 4, 8 or 16
  localparam int unsigned SETS = 64;
  localparam int unsigned SET_W = 6;
  localparam int unsigned TAG_W = PAW - 12;
  // The lowest bits of the D-cache tags are flip-flops: they choose the way before the SRAM has delivered
  // the rest of the tag.  No two lines of a set have the same ones (see the fill engine in lv_dcache).
  // With pages at random places, one of 40 full sets of 4 ways would have two such lines.  Twice the
  // ways need two more bits for the same share.
  localparam int unsigned PTG_W = 2 * $clog2(DC_WAYS) + 4;  // 8, 10, 12
  localparam int unsigned DTG_W = TAG_W - 8;  // D-cache tag in the SRAM: without the lowest 8 bits
  // Miss registers of the D-cache: lines on their way from the memory, demand misses and prefetches.  4, 8 or 16
`ifndef LV_MSHR_N
  `define LV_MSHR_N 8
`endif
  localparam int unsigned NMSHR = `LV_MSHR_N;
  localparam int unsigned MSW   = $clog2(NMSHR);
  // Evict buffers of the D-cache: lines on their way to the memory, until its answer.  2 or 4
`ifndef LV_EV_N
  `define LV_EV_N 4
`endif
  localparam int unsigned NEV = `LV_EV_N;
  localparam int unsigned EVW = $clog2(NEV);
  // Fill buffers of the I-cache, 2 or 4, and lines that are fetched ahead after a miss, at most one fewer
`ifndef LV_IC_FB_N
  `define LV_IC_FB_N 2
`endif
  localparam int unsigned NFB = `LV_IC_FB_N;
  localparam int unsigned FBW = $clog2(NFB);
`ifndef LV_IC_PF_N
  `define LV_IC_PF_N 1
`endif
  localparam int unsigned IC_PF    = `LV_IC_PF_N;
  // Reads that can be open on the bus, one of them is not cached
  localparam int unsigned BUS_RD_N = NMSHR + NFB + 1;
  // Stream prefetcher of the D-cache: streams, a power of two; lines that a stream runs ahead, 1 to 15; miss registers that have to be
  // free before it takes one, so that the others stay for loads and stores
`ifndef LV_PS_N
  `define LV_PS_N 4
`endif
  localparam int unsigned PS_N = `LV_PS_N;
`ifndef LV_PS_DEG
  `define LV_PS_DEG 6
`endif
  localparam int unsigned PS_DEG = `LV_PS_DEG;
`ifndef LV_PS_FREE
  `define LV_PS_FREE 2
`endif
  localparam int unsigned PS_FREE   = `LV_PS_FREE;
  localparam int unsigned ITLB_N    = 16;
  localparam int unsigned DTLB_N    = 32;
  localparam int unsigned STLB_SETS = 128;          // unified second-level TLB
  localparam int unsigned STLB_WAYS = 4;
  localparam int unsigned ASIDW     = 16;
  // Physical memory protection: entries that can be written, 1 to 64; the others of the 64 read as zero
`ifndef LV_PMP_N
  `define LV_PMP_N 16
`endif
  localparam int unsigned PMP_N = `LV_PMP_N;
  // Performance monitoring: counters mhpmcounter3 and up, 1 to 29; the others read as zero
`ifndef LV_HPM_N
  `define LV_HPM_N 8
`endif
  localparam int unsigned HPM_N = `LV_HPM_N;
  // Events: mhpmevent has EVT_S bits to choose one of EVT_N.  Those below EVT_M and the EVT_X in evt_x can count several in a cycle,
  // the others one.  The numbers are documented in docs/performance-counters.md and used by the device tree and by programs: do not
  // change them.
  localparam int unsigned EVT_S = 7;
  localparam int unsigned EVT_N = 1 << EVT_S;
  localparam int unsigned EVT_M = 32;
  localparam int unsigned EVT_X = 6;
  localparam int unsigned EVT_W = (BUS_RD_N > 15) ? 5 : 4;  // the largest ones: reads on the bus, instructions that start (9)
  typedef struct packed {
    logic [EVT_X-1:0][EVT_W-1:0] more;  // see evt_x
    logic [EVT_N-1:EVT_M]        one;
    logic [EVT_M-1:0][EVT_W-1:0] many;
  } evt_t;
  localparam int unsigned EV_CYCLES = 1,  // cycles
  EV_INSTRET = 2,  // instructions that retire
  EV_BR_EXEC = 3,  // branches and indirect jumps executed, also on a wrong path
  EV_BR_MISP = 4,  // ... mispredicted
  EV_IC_MISS = 5,  // lines requested by the instruction cache
  EV_DC_MISS = 6,  // ... by the data cache for loads, stores and page table walks
  EV_WALK = 7,  // page table walks
  EV_LOAD = 8,  // loads
  EV_STORE = 9,  // stores, also SC, AMO and cbo.zero
  EV_FE_EMPTY = 10,  // cycles without an instruction from the front end
  EV_DS_STALL = 11,  // cycles in which an instruction waits for its queue
  EV_TRAP = 12,  // traps
  EV_IRQ = 13,  // ... interrupts
  EV_LD_CANCEL = 14,  // cycles in which readers of a load are issued again
  EV_ORDER = 15,  // order of loads and stores was wrong: starts again behind it
  // the slots of dispatch, DW in each cycle that is not spent in WFI: 16 = 17 + 18 + 19 + 20
  EV_SLOTS = 16, EV_SLOTS_DISP = 17,  // an instruction goes
  EV_SLOTS_FE = 18,  // empty, because the front end has not delivered
  EV_SLOTS_BE = 19,  // empty, because there is no room behind it
  EV_SLOTS_REC   = 20,  // empty, because the pipeline starts again after a wrong path, a trap or a flush
  EV_SLOTS_MEM   = 21,  // those of 19 with an unfinished load as the oldest instruction, or with a full store buffer
  EV_STARTED = 22,  // instructions that leave the queues, again after a cancelled load
  EV_MSHR_SUM = 23,  // miss registers in use, summed over the cycles
  EV_BUS_RD_SUM = 24,  // reads on the bus without their last beat, summed over the cycles
  EV_BR_RET = 25,  // branches and jumps that retire
  EV_BR_COND = 26,  // conditional branches executed, also on a wrong path
  EV_FP_RET = 27,  // instructions that retire and write an FP register
  EV_LD_MISS = 28,  // loads that retire and have missed the data cache
  EV_LD_FWD = 29,  // loads that retire with data of a store that was still waiting
  EV_DTLB_LD = 30,  // loads that retire and had no translation in the first-level TLB
  EV_RETURN = 31,  // function returns that retire
  // front end
  EV_FETCH = 32,  // blocks from the instruction cache
  EV_IC_PF = 33,  // lines requested in advance
  EV_IC_WAIT = 34,  // cycles in which the fetch waits for its line
  EV_IC_NOBUF = 35,  // ... and all fill buffers are in use
  EV_IB_FULL = 36,  // cycles in which the fetch waits for room in the instruction buffer
  EV_ITLB_MISS = 37,  // fetches without a translation in the first-level TLB
  EV_ITLB_WAIT = 38,  // cycles in which the fetch waits for it
  EV_PRED_FIX = 39,  // F2 has predicted another successor than the next block
  EV_DEC_REDIR   = 40,  // the decode stage corrects the prediction: jump, call, return or taken branch that the BTB did not have
  EV_BTB_MISS = 41,  // those of 4 that were taken and not in the BTB
  EV_MISP_DIR = 42,  // mispredicted conditional branches: 4 = 42 + 43 + 44
  EV_MISP_RET = 43,  // ... returns
  EV_MISP_IND = 44,  // ... other indirect jumps
  // issue and execution
  EV_START_0     = 48,  // cycles in which no instruction starts; 49 to 52: 1 to 4 start; 53: five or more
  EV_ROB_FULL = 54,  // cycles in which an instruction waits for the reorder buffer
  EV_IQI_FULL = 55,  // ... for its integer queue
  EV_IQM_FULL = 56,  // ... for the memory queue
  EV_IQF_FULL = 57,  // ... for the FP queue
  EV_LQ_FULL = 58,  // ... for the load queue
  EV_SQ_FULL = 59,  // ... for the store queue
  EV_NO_REG = 60,  // ... for physical registers
  EV_NO_SNAP     = 61,  // ... for a checkpoint of the rename maps: none is free, or the group has more branches than NSN
  EV_DIV_BUSY = 62,  // cycles in which the integer divider works
  EV_FDIV_BUSY = 63,  // ... the FP divider
  // memory
  EV_LD_RETRY = 64,  // loads that start again from the load queue
  EV_LD_WAIT_ST  = 65,  // a load cannot take the data of an older store, or waits for FENCE or FU_AMO; again at every attempt
  EV_LD_WAIT_STA = 66,  // ... waits for the addresses of older stores
  EV_MISS_WAIT = 67,  // a miss finds all miss registers in use; again at every attempt
  EV_DTLB_ST = 68,  // stores that retire and had no translation in the first-level TLB
  EV_STLB_I = 69,  // translations from the second-level TLB for fetches
  EV_STLB_D = 70,  // ... for loads and stores
  EV_WALK_I = 71,  // page table walks for fetches: 7 = 71 + 72
  EV_WALK_D = 72,  // ... for loads and stores
  EV_WALK_CYC = 73,  // cycles of page table walks
  EV_DC_MISS_ST = 74,  // those of 6 for stores
  EV_DC_PF = 75,  // lines that the data cache requests in advance
  EV_DC_PF_USE = 76,  // ... and that the program has reached
  EV_DC_WB = 77,  // lines written back
  EV_SB_FULL = 78,  // cycles in which a committed store waits for the store buffer
  EV_SB_JOIN = 79,  // stores that join an entry of the store buffer
  // miss registers and bus
  EV_MSHR_BUSY = 80,  // cycles with a miss register in use
  EV_MSHR_FULL = 81,  // cycles with all of them in use
  EV_EVB_FULL = 82,  // cycles with all evict buffers in use
  EV_BUS_RD = 83,  // reads on the bus: 83 = 84 + 85 + 86
  EV_BUS_RD_I = 84,  // ... lines for the instruction cache
  EV_BUS_RD_D = 85,  // ... lines for the data cache
  EV_UC_RD = 86,  // ... that are not cached
  EV_BUS_RBEAT = 87,  // beats of read data
  EV_BUS_RD_BUSY = 88,  // cycles with a read on the bus
  EV_BUS_AR_WAIT = 89,  // cycles in which a read request waits for the bus
  EV_BUS_WR = 90,  // writes on the bus: 90 = 77 + 91
  EV_UC_WR = 91,  // ... that are not cached
  EV_BUS_WBEAT = 92,  // beats of write data
  EV_BUS_W_WAIT  = 93,  // cycles in which a write request, or data behind their request, wait for the bus
  // retirement and system
  EV_NO_RET = 96,  // cycles in which no instruction retires
  EV_ROB_EMPTY = 97,  // cycles without an instruction in the reorder buffer
  EV_HEAD_LD = 98,  // cycles in which the oldest instruction is an unfinished load
  EV_PAGE_FAULT = 99,  // those of 12 for page faults
  EV_AMO = 100,  // LR, SC and AMO
  EV_SC_FAIL = 101,  // SC without success
  EV_FENCE = 102,  // FENCE
  EV_CSR = 103,  // CSR instructions
  EV_WFI_CYC = 104,  // cycles in WFI
  EV_RESTART = 105,  // restarts behind an instruction that changes the state of the machine
  EV_SFENCE = 106,  // SFENCE.VMA and SFENCE.INVAL.IR
  EV_FENCE_I = 107,  // FENCE.I
  EV_XRET = 108,  // MRET and SRET
  EV_INT_WAIT = 109,  // cycles in which an interrupt waits until it is taken
  EV_CBO = 110;  // cache-block operations
  // Events from EVT_M on that can happen several times in a cycle: their places in evt_t.more, where evt_t.one stays 0
  localparam int unsigned EVX_LD_WAIT_ST = 0, EVX_LD_WAIT_STA = 1, EVX_DTLB_ST = 2, EVX_DC_PF_USE = 3, EVX_FENCE = 4, EVX_CBO = 5;
  function automatic logic [EVT_S-1:0] evt_x(input int unsigned k);
    case (k)
      EVX_LD_WAIT_ST: return EVT_S'(EV_LD_WAIT_ST);
      EVX_LD_WAIT_STA: return EVT_S'(EV_LD_WAIT_STA);
      EVX_DTLB_ST: return EVT_S'(EV_DTLB_ST);
      EVX_DC_PF_USE: return EVT_S'(EV_DC_PF_USE);
      EVX_FENCE: return EVT_S'(EV_FENCE);
      default: return EVT_S'(EV_CBO);
    endcase
  endfunction
  // how often event n has happened
  function automatic logic [EVT_W-1:0] evt_num(input evt_t e, input logic [EVT_S-1:0] n);
    logic [EVT_N-1:0] o;
    logic [EVT_W-1:0] r;
    o = '0;
    o[EVT_N-1:EVT_M] = e.one;
    r = (n < EVT_S'(EVT_M)) ? e.many[n[$clog2(EVT_M)-1:0]] : EVT_W'(o[n]);
    for (int unsigned k = 0; k < EVT_X; k++) if (n == evt_x(k)) r = r | e.more[k];
    return r;
  endfunction
  // What the units report for them, see the end of lv_core.sv.  All of it comes from flip-flops or has little logic behind them.
  typedef struct packed {  // front end
    logic fetch, pf, ic_wait, ic_nobuf, ib_full, tlb, tlb_wait, fix;
  } ev_fe_t;
  typedef struct packed {  // reorder buffer
    logic [DW-1:0] br, ret, fp;  // of the instructions that retire
    logic empty, head_ld, restart;
  } ev_rob_t;
  typedef struct packed {  // load/store unit
    logic [DW-1:0] ld_miss, ld_fwd, tlb_ld;  // of the loads that retire
    logic [2:0] tlb_st, fence, cbo;  // of the stores, FENCE and cache-block operations that retire
    logic [NLP-1:0] wait_st, wait_sta;  // of the loads in M4
    logic retry, sb_full, amo, sc_fail;
  } ev_ls_t;
  typedef struct packed {  // data cache
    logic [NMSHR-1:0] ms;  // miss registers in use
    logic [PS_N-1:0] pf_use;  // streams whose next line the program has reached
    logic miss_st, full, pf, sb_join, evb_full;
  } ev_dc_t;
  typedef struct packed {  // page table walker
    logic l2i, l2d, wki, wkd, walk;
  } ev_mm_t;
  typedef struct packed {  // bus
    logic [$clog2(BUS_RD_N + 1)-1:0] rd_n;  // reads without their last beat
    logic rd_i, rd_d, rd_u, rbeat, ar_wait, wr_d, wr_u, wbeat, w_wait;
  } ev_bus_t;

  // Cacheable physical range.  Everything below DRAM_BASE is strongly ordered
  // I/O; everything outside of both ranges raises an access fault.
  localparam logic [PAW-1:0] DRAM_BASE = 40'h00_8000_0000;

  function automatic logic pa_cacheable(input logic [PAW-1:0] pa, input logic [PAW-1:0] dram_end);
    return (pa >= DRAM_BASE) && (pa < dram_end);
  endfunction
  function automatic logic pa_io(input logic [PAW-1:0] pa);
    return pa < DRAM_BASE;
  endfunction

  // --------------------------------------------------------------------------
  // Tags with wrap bit, age comparison
  // --------------------------------------------------------------------------
  typedef logic [ROB_W:0] rob_t;  // {wrap, index}
  typedef logic [LQ_W:0] lqt_t;
  typedef logic [SQ_W:0] sqt_t;
  typedef logic [TGW-1:0] ptag_t;  // {is_fp, preg}
  typedef logic [VAW-1:0] vpc_t;
  // A program counter has 40 bits.  An address that does not fit (the upper bits are neither zero nor copies of bit 38)
  // must not turn into a valid one: it becomes another address that no translation and no memory has.
  function automatic vpc_t pc_fit(input logic [63:39] hi, input vpc_t a);
    return (hi == {25{a[38]}} || hi == 25'd0) ? a : {~a[38], a[38:0]};
  endfunction

  // a is strictly younger than b
  function automatic logic rob_younger(input rob_t a, input rob_t b);
    return (a[ROB_W] ^ b[ROB_W]) ^ (a[ROB_W-1:0] > b[ROB_W-1:0]);
  endfunction

  // Pipeline kill: either everything, or everything younger than .rob
  typedef struct packed {
    logic all;
    logic valid;
    rob_t rob;
    // The same for each branch unit, before the older one is chosen: what is younger than any of them is younger than the oldest.
    logic [NBR-1:0] bv;
    rob_t [NBR-1:0] br;
  } kill_t;

  function automatic logic is_killed(input kill_t k, input rob_t r);
    is_killed = k.all;
    for (int n = 0; n < NBR; n++) is_killed |= k.bv[n] & rob_younger(r, k.br[n]);
  endfunction

  // --------------------------------------------------------------------------
  // Functional units and operations
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    FU_NONE  = 4'd0,   // completes at dispatch (exceptions, nops, xRET)
    FU_ALU   = 4'd1,
    FU_BRU   = 4'd2,   // conditional branches and JALR
    FU_MUL   = 4'd3,
    FU_DIV   = 4'd4,
    FU_CSR   = 4'd5,   // executes at ROB head
    FU_SYS   = 4'd6,   // executes at ROB head: WFI, SFENCE.VMA, FENCE.I
    FU_LD    = 4'd7,
    FU_ST    = 4'd8,
    FU_AMO   = 4'd9,   // AMO, LR, SC, cache-block operations
    FU_FENCE = 4'd10,
    FU_FP    = 4'd11
  } fu_e;

  typedef enum logic [5:0] {
    ALU_ADD = 6'd0,
    ALU_SUB = 6'd1,
    ALU_SLL = 6'd2,
    ALU_SLT = 6'd3,
    ALU_SLTU = 6'd4,
    ALU_XOR = 6'd5,
    ALU_SRL = 6'd6,
    ALU_SRA = 6'd7,
    ALU_OR = 6'd8,
    ALU_AND = 6'd9,
    ALU_LUI = 6'd10,
    ALU_LINK = 6'd11,
    // Zba
    ALU_SH1ADD = 6'd12,
    ALU_SH2ADD = 6'd13,
    ALU_SH3ADD = 6'd14,
    ALU_ADDUW = 6'd15,
    ALU_SH1ADDUW = 6'd16,
    ALU_SH2ADDUW = 6'd17,
    ALU_SH3ADDUW = 6'd18,
    ALU_SLLIUW = 6'd19,
    // Zbb
    ALU_ANDN = 6'd20,
    ALU_ORN = 6'd21,
    ALU_XNOR = 6'd22,
    ALU_CLZ = 6'd23,
    ALU_CTZ = 6'd24,
    ALU_MAX = 6'd26,
    ALU_MAXU = 6'd27,
    ALU_MIN = 6'd28,
    ALU_MINU = 6'd29,
    ALU_SEXTB = 6'd30,
    ALU_SEXTH = 6'd31,
    ALU_ZEXTH = 6'd32,
    ALU_ROL = 6'd33,
    ALU_ROR = 6'd34,
    ALU_ORCB = 6'd35,
    ALU_REV8 = 6'd36,
    // Zbs
    ALU_BCLR = 6'd37,
    ALU_BEXT = 6'd38,
    ALU_BINV = 6'd39,
    ALU_BSET = 6'd40,
    // Zicond
    ALU_CZEQZ = 6'd41,
    ALU_CZNEZ = 6'd42
  } alu_e;

  // Branch op: funct3 for conditional branches
  localparam logic [5:0] BR_JALR = 6'b001000;

  // MUL/DIV op = funct3; the multiplier also counts bits
  localparam logic [5:0] MUL_CPOP = 6'b001000;

  // CSR op = funct3 ; SYS ops
  localparam logic [5:0] SYS_WFI = 6'd0;
  localparam logic [5:0] SYS_SFENCE = 6'd1;
  localparam logic [5:0] SYS_FENCEI = 6'd2;

  // Memory op: [2:0]=funct3.  AMO op: [4:0]=funct5, size from .w
  localparam logic [4:0] AMO_ADD = 5'b00000, AMO_SWAP = 5'b00001, AMO_LR   = 5'b00010,
                         AMO_SC  = 5'b00011, AMO_XOR  = 5'b00100, AMO_OR   = 5'b01000,
                         AMO_AND = 5'b01100, AMO_MIN  = 5'b10000, AMO_MAX  = 5'b10100,
                         AMO_MINU= 5'b11000, AMO_MAXU = 5'b11100;
  // Cache-block operations (Zicbom) take the way of an LR without a result.  [1]: invalidate, [0]: write back
  // cbo.zero (Zicboz) takes the way of an AMO without a result: it needs the rights of a store.
  localparam logic [4:0] CBO_CLEAN = 5'b00101, CBO_INVAL = 5'b00110, CBO_FLUSH = 5'b00111, CBO_ZERO = 5'b01010;
  function automatic logic is_cbo(input logic [4:0] op);
    return (op[4:2] == 3'b001) & (op[1:0] != 2'b00);
  endfunction
  function automatic logic is_cbz(input logic [4:0] op);
    return op[3] & op[1];
  endfunction
  // what the present privilege mode may do with cache blocks (menvcfg, senvcfg)
  typedef struct packed {
    logic cf;  // clean and flush
    logic iv;  // invalidate
    logic fl;  // ... which has to be a flush
    logic ze;  // zero
  } cbe_t;

  // --------------------------------------------------------------------------
  // Floating point operations, latency classes and per-format latencies
  // --------------------------------------------------------------------------
  typedef enum logic [5:0] {
    FP_ADD = 6'd0,
    FP_SUB = 6'd1,
    FP_MUL = 6'd2,
    FP_MADD = 6'd3,
    FP_MSUB = 6'd4,
    FP_NMSUB = 6'd5,
    FP_NMADD = 6'd6,
    FP_DIV = 6'd7,
    FP_SQRT = 6'd8,
    FP_SGNJ = 6'd9,
    FP_SGNJN = 6'd10,
    FP_SGNJX = 6'd11,
    FP_MIN = 6'd12,
    FP_MAX = 6'd13,
    FP_LE = 6'd14,
    FP_LT = 6'd15,
    FP_EQ = 6'd16,
    FP_CLASS = 6'd17,
    FP_MVXF = 6'd18,
    FP_MVFX = 6'd19,
    FP_F2W = 6'd20,  // to FP_LU2F: bits 1:0 are those of rs2, 64 bits and unsigned
    FP_F2WU = 6'd21,
    FP_F2L = 6'd22,
    FP_F2LU = 6'd23,
    FP_W2F = 6'd24,
    FP_WU2F = 6'd25,
    FP_L2F = 6'd26,
    FP_LU2F = 6'd27,
    FP_F2F = 6'd28,
    // Zfa.  The conversion unit looks at the lowest four bits only: FP_RND, FP_RNDX and FP_F2MOD differ there from the ones above.
    FP_MINM = 6'd29,
    FP_MAXM = 6'd30,
    FP_LEQ = 6'd31,
    FP_LTQ = 6'd32,
    FP_RND = 6'd33,  // to an integral value
    FP_RNDX = 6'd34,  // ... and tells if it is another one
    FP_F2MOD = 6'd35,
    FP_LI = 6'd36,    // to 39: bits 4:3 of the number of the constant, the others are in the rounding mode
    // Zfhmin.  Half precision has no arithmetic, so it is no format of its own: these moves count as single precision, and a
    // conversion has the format on its other side.  FP_H2F and FP_F2H differ from all other conversions in the lowest four bits.
    FP_MVXH = 6'd40,
    FP_MVHX = 6'd41,
    FP_H2F = 6'd45,  // from half precision
    FP_F2H = 6'd46  // to half precision
  } fpop_e;

  localparam logic FMT_S = 1'b0;
  localparam logic FMT_D = 1'b1;

  // Latency classes.  Each (class, format) pair has an independent latency.
  typedef enum logic [1:0] {
    FPC_FMA  = 2'd0,  // add, sub, mul, fused multiply-add
    FPC_CONV = 2'd1,  // int<->fp and fp<->fp conversions
    FPC_MISC = 2'd2,  // sign injection, min/max, compare, classify, moves
    FPC_DIV  = 2'd3   // iterative divide / square root (variable latency)
  } fpcls_e;

  localparam int unsigned FP_LAT_FMA_S  = `LV_FP_LAT_FMA_S;
  localparam int unsigned FP_LAT_FMA_D  = `LV_FP_LAT_FMA_D;
  localparam int unsigned FP_LAT_CONV_S = `LV_FP_LAT_CONV_S;
  localparam int unsigned FP_LAT_CONV_D = `LV_FP_LAT_CONV_D;
  localparam int unsigned FP_LAT_MISC_S = `LV_FP_LAT_MISC_S;
  localparam int unsigned FP_LAT_MISC_D = `LV_FP_LAT_MISC_D;
  localparam int unsigned FP_LAT_MAX    = 8;     // depth of the result-bus reservation

  function automatic fpcls_e fp_class(input logic [5:0] op);
    case (op)
      FP_ADD, FP_SUB, FP_MUL, FP_MADD, FP_MSUB, FP_NMSUB, FP_NMADD:               return FPC_FMA;
      FP_DIV, FP_SQRT:                                                            return FPC_DIV;
      FP_F2W, FP_F2WU, FP_F2L, FP_F2LU, FP_W2F, FP_WU2F, FP_L2F, FP_LU2F, FP_F2F: return FPC_CONV;
      FP_RND, FP_RNDX, FP_F2MOD, FP_H2F, FP_F2H:                                  return FPC_CONV;
      default:                                                                    return FPC_MISC;
    endcase
  endfunction
  // operations that every FP pipe has: multiply-adds, and simple ones from FP registers to an FP register
  function automatic logic fp_any(input logic [5:0] op, input logic rd_fp, input logic rs1_int);
    fpcls_e c;
    c = fp_class(op);
    return (c == FPC_FMA) | ((c == FPC_MISC) & rd_fp & ~rs1_int);
  endfunction

  function automatic logic [3:0] fp_latency(input logic [1:0] cls, input logic fmt);
    case (cls)
      FPC_FMA:  return (fmt == FMT_S) ? 4'(FP_LAT_FMA_S) : 4'(FP_LAT_FMA_D);
      FPC_CONV: return (fmt == FMT_S) ? 4'(FP_LAT_CONV_S) : 4'(FP_LAT_CONV_D);
      FPC_MISC: return (fmt == FMT_S) ? 4'(FP_LAT_MISC_S) : 4'(FP_LAT_MISC_D);
      default:  return 4'd0;
    endcase
  endfunction

  // --------------------------------------------------------------------------
  // Exceptions
  // --------------------------------------------------------------------------
  localparam logic [4:0] EXC_IADDR   = 5'd0,  EXC_IACCESS = 5'd1,  EXC_ILLEGAL = 5'd2,
                         EXC_BREAK   = 5'd3,  EXC_LADDR   = 5'd4,  EXC_LACCESS = 5'd5,
                         EXC_SADDR   = 5'd6,  EXC_SACCESS = 5'd7,  EXC_UCALL   = 5'd8,
                         EXC_SCALL   = 5'd9,  EXC_MCALL   = 5'd11, EXC_IPAGE   = 5'd12,
                         EXC_LPAGE   = 5'd13, EXC_SPAGE   = 5'd15;
  localparam logic [4:0] EXC_INTR = 5'd31;  // internal: interrupt marker

  localparam logic [1:0] PRV_U = 2'd0, PRV_S = 2'd1, PRV_M = 2'd3;

  // --------------------------------------------------------------------------
  // Branch prediction
  // --------------------------------------------------------------------------
  typedef enum logic [1:0] {
    BT_COND = 2'd0,
    BT_JUMP = 2'd1,
    BT_CALL = 2'd2,
    BT_RET  = 2'd3
  } brty_e;

  typedef struct packed {
    logic [TG_TW-1:0] tag;
    logic [2:0]       slot;  // halfword of the block the branch ends in
    logic [2:0]       ctr;   // taken if >= 4
    logic [TG_UW-1:0] u;     // has been useful: 1, or the period in which it was (lv_bpu)
  } tge_t;

  // A fetch finds its rows in the tagged tables with the history at the entry of the fetch before.  This is what the taken branch
  // between the two has changed in the history, apart from the shift.
  typedef struct packed {
    logic       tk;   // there was one
    logic [1:0] top;  // bits that have left the history
    logic [3:0] low;  // bits that the hash of the branch has changed
  } hback_t;

  // Prediction record of a fetch, kept for repair and training
  typedef struct packed {
    logic [TG_N-1:0]      tm;       // tagged tables: tag match
    logic [TG_N-1:0][2:0] slot;     // ... halfword
    logic [TG_N-1:0][2:0] tc;       // ... counter
    logic [TG_N-1:0]      tu;       // ... has been useful
    logic [3:0][1:0]      ctr;      // direction counters read for this block
    logic [1:0]           btb_hit;  // which BTB ways hit
    logic [1:0][2:0]      btb_off;  // ... and at which halfword
  } bpsub_t;  // for 16 bytes
  typedef struct packed {
    logic taken;
    vpc_t target;
    logic [GHR_W-1:0] ghr;  // history at the entry of this fetch
    hback_t hb;  // ... of the one before
    logic [RAS_W-1:0] ras_ptr;  // RAS state before this fetch
    vpc_t ras_top;
    bpsub_t [FSB-1:0] s;
  } bpmeta_t;

  // Per branch record carried to the branch unit
  typedef struct packed {
    logic                 taken;
    vpc_t                 target;
    logic [GHR_W-1:0]     ghr;
    hback_t               hb;
    logic [TG_N-1:0]      th;       // tagged entry belongs to this branch
    logic [TG_N-1:0][2:0] tc;
    logic [TG_N-1:0]      tu;
    logic [RAS_W-1:0]     ras_ptr;
    vpc_t                 ras_top;
    logic [1:0]           ctr;
    logic                 btb_hit;
    logic                 btb_way;
    brty_e                ty;
  } brinfo_t;

  typedef struct packed {
    logic valid;
    vpc_t pc;
    logic ghr_v;  // restore history / RAS
    logic [GHR_W-1:0] ghr;  // new history
    hback_t hb;
    logic same;  // the target is in the same 16 bytes: it keeps its rows
    logic [TG_N-1:0][TG_IW-1:0] tfx;  // hash for these rows
    logic [TG_N-1:0][TG_IW-1:0] fx;  // ... for those of another target: of the history at the entry of the previous block
    logic ras_v;
    logic [RAS_W-1:0] ras_ptr;
    logic ras_top_v;
    vpc_t ras_top;  // written at ras_ptr
    logic nopred;  // suppress prediction for the first block
    logic park;  // only stop fetching: debug mode waits for its next program
  } redirect_t;

  // --------------------------------------------------------------------------
  // Debug module (lv_dbg) and core
  // --------------------------------------------------------------------------
  localparam logic [11:0] CSR_DCSR = 12'h7B0, CSR_DPC = 12'h7B1, CSR_DSCR0 = 12'h7B2, CSR_DSCR1 = 12'h7B3,
                          CSR_DDATA = 12'h7B4,     // data register of the debug module
  CSR_DTMP = 12'h7B5;  // keeps x8 during the access to another register
  typedef struct packed {
    logic              haltreq;  // level
    logic              rsthalt;  // ... because of a halt after reset
    logic              resume;   // pulses, only while the core is halted and idle
    logic              go;       // run the program
    logic              go3;      // ... from slot 3 on
    logic [2:0][127:0] prog;     // slots 0-3, 4-7, 8-11; slots 12-15 are ebreak
    logic [63:0]       data;     // reads of DDATA
  } dbg_req_t;
  typedef struct packed {
    logic        halted;
    logic        done;    // the program has ended
    logic        exc;     // ... with an exception
    logic        exc_pb;  // ... in the program buffer
    logic        dacc;    // an instruction reads or writes DDATA
    logic        dwe;     // write of DDATA
    logic [63:0] dwd;
  } dbg_rsp_t;
  // address of the debug program, as the core sees it; its bits 5:2 are the slot
  localparam vpc_t DBG_PC = 40'h800;

  typedef struct packed {
    logic  valid;   // BTB write
    logic  inval;
    vpc_t  pc;      // address of the last halfword of the branch
    vpc_t  target;
    brty_e ty;
    logic  way_v;
    logic  way;
  } bpupd_t;

  // Training of the direction predictor with a resolved conditional branch.  All
  // values are those read at the prediction.
  typedef struct packed {
    logic                       valid;
    logic                       taken;
    vpc_t                       pc;     // address of the last halfword of the branch
    logic [1:0]                 ctr;
    logic [TG_N-1:0][TG_IW-1:0] tfx;    // hash of the history for the rows
    logic [TG_N-1:0][TG_TW-1:0] tft;    // ... for the tags
    logic [TG_N-1:0]            th;
    logic [TG_N-1:0][2:0]       tc;
    logic [TG_N-1:0]            tu;
  } bptrn_t;

  // Global history: every taken control transfer shifts in two bits and a hash of its
  // address and target
  function automatic logic [5:0] hist_mix(input vpc_t brpc, input vpc_t tgt);
    return brpc[6:1] ^ tgt[7:2];
  endfunction
  function automatic logic [GHR_W-1:0] hist_tk(input logic [GHR_W-1:0] h, input vpc_t brpc,
                                               input vpc_t tgt);
    return {h[GHR_W-3:0], 2'b00} ^ GHR_W'(hist_mix(brpc, tgt));
  endfunction

  // The way back to h, the history before a branch, and the step back along it
  function automatic hback_t hist_mark(input logic [GHR_W-1:0] h, input logic tk);
    return '{tk: tk, top: h[GHR_W-1:GHR_W-2], low: h[3:0]};
  endfunction
  function automatic logic [GHR_W-1:0] hist_back(input logic [GHR_W-1:0] h, input hback_t b);
    return b.tk ? {b.top, h[GHR_W-1:6], b.low} : h;
  endfunction

  // A fetch takes FSB blocks of 16 bytes, but never leaves its cache line.  With two banks, block address bit 0 is the
  // bank, so the block in bank b is the one at pc or the one behind it.
  function automatic vpc_t bank_pc(input vpc_t pc, input int unsigned b);
    vpc_t r;
    r = pc;
    if (FSB == 2) begin
      r[4] = (b == 1);
      if (b == 0)
        r[5] = pc[5] | pc[4];          // in the last block of a line there is no second one, and this is of no use
    end
    return r;
  endfunction
  function automatic vpc_t fetch_seq(input vpc_t pc);  // the fetch behind the one at pc
    if (FSB == 1) return {pc[VAW-1:4] + 36'd1, 4'b0};
    return {pc[VAW-1:6] + 34'(pc[5]), pc[5] ? 2'b00 : {1'b1, pc[4]}, 4'b0};
  endfunction
  function automatic vpc_t fetch_pos(
      input vpc_t pc, input logic [PSW-1:0] p
  );  // address of the halfword at position p
    if (FSB == 1) return {pc[VAW-1:4], p[2:0], 1'b0};
    return {pc[VAW-1:6], pc[5:4] + {1'b0, p[PSW-1]}, p[2:0], 1'b0};
  endfunction

  // Bits of history of each tagged table: nearly a geometric row, the last one takes all
  function automatic int unsigned tg_len(input int unsigned t);
    logic l;
    l = GHR_W > 96;
    if (t >= TG_N - 1) return GHR_W;
    case (8 * TG_N + t)
      8 * 4 + 0: return 8;
      8 * 4 + 1: return l ? 20 : 18;
      8 * 4 + 2: return l ? 48 : 36;
      8 * 5 + 0: return l ? 8 : 6;
      8 * 5 + 1: return l ? 16 : 12;
      8 * 5 + 2: return l ? 30 : 22;
      8 * 5 + 3: return l ? 60 : 38;
      8 * 6 + 0: return l ? 8 : 6;
      8 * 6 + 1: return l ? 14 : 10;
      8 * 6 + 2: return l ? 26 : 16;
      8 * 6 + 3: return l ? 46 : 26;
      default:   return l ? 80 : 42;
    endcase
  endfunction
  // Row and tag hashes of the tagged tables
  function automatic logic [TG_IW-1:0] tg_fidx(input int unsigned t, input logic [GHR_W-1:0] h);
    logic [TG_IW-1:0] r;
    r = '0;
    for (int unsigned i = 0; i < GHR_W; i++) if (i < tg_len(t)) r[i%TG_IW] ^= h[i];
    return r;
  endfunction
  function automatic logic [TG_IW-1:0] tg_row(input vpc_t pc, input logic [TG_IW-1:0] f);
    return pc[4+FSW+:TG_IW] ^ pc[4+FSW+TG_IW+:TG_IW] ^ f;
  endfunction
  function automatic logic [TG_TW-1:0] tg_ftag(input int unsigned t, input logic [GHR_W-1:0] h);
    logic [TG_TW-1:0] r;
    logic [TG_TW-2:0] q;
    r = '0;
    q = '0;
    for (int unsigned i = 0; i < GHR_W; i++)
    if (i < tg_len(t)) begin
      r[i%TG_TW] ^= h[i];
      q[i%(TG_TW-1)] ^= h[i];
    end
    return r ^ {q, 1'b0};
  endfunction
  // ... of all tables
  function automatic logic [TG_N-1:0][TG_IW-1:0] tg_fidxs(input logic [GHR_W-1:0] h);
    for (int unsigned t = 0; t < TG_N; t++) tg_fidxs[t] = tg_fidx(t, h);
  endfunction
  function automatic logic [TG_N-1:0][TG_TW-1:0] tg_ftags(input logic [GHR_W-1:0] h);
    for (int unsigned t = 0; t < TG_N; t++) tg_ftags[t] = tg_ftag(t, h);
  endfunction
  // The record that trains the direction tables, from that of the prediction and the outcome
  function automatic bptrn_t mk_trn(input brinfo_t b, input logic taken, input vpc_t pc);
    bptrn_t r;
    r.valid = 1'b1;
    r.taken = taken;
    r.pc    = pc;
    r.ctr   = b.ctr;
    r.tfx   = tg_fidxs(hist_back(b.ghr, b.hb));
    r.tft   = tg_ftags(b.ghr);
    r.th    = b.th;
    r.tc    = b.tc;
    r.tu    = b.tu;
    return r;
  endfunction
  // An entry counts if it has been useful, or if its counter is not one of the two in the middle.  Otherwise it is new, and
  // counts as long as new entries predict better than the next shorter history (un).
  function automatic logic tg_use(input logic u, input logic un, input logic [2:0] c);
    return u | un | ((c != 3'd3) & (c != 3'd4));
  endfunction
  // Direction of a branch: the entry with the longest history that counts (v), without one the bimodal counter (b).
  // Neighbours are joined first: three steps for 4 to 6 tables.  g: this part says taken, n: it says nothing.  Place 7 has the
  // longest history, the place below the tables the counter.
  function automatic logic tg_dir(input logic [TG_N-1:0] v, input logic [TG_N-1:0] c,
                                  input logic b);
    logic [7:0] g, n;
    g = '0;
    n = '1;
    for (int t = 0; t < TG_N; t++) begin
      g[8-TG_N+t] = v[t] & c[t];
      n[8-TG_N+t] = ~v[t];
    end
    g[7-TG_N] = b;
    for (int k = 4; k > 0; k = k / 2)
    for (int i = 0; i < k; i++) begin
      g[i] = g[2*i+1] | (n[2*i+1] & g[2*i]);
      n[i] = n[2*i+1] & n[2*i];
    end
    return g[0];
  endfunction

  // --------------------------------------------------------------------------
  // SRAM macro interface (ports sram_* of lv_core)
  //
  // The core contains no large memory: every array below is a request driven
  // by the core and a read-data input.  Contract for all of them:
  //   * inputs are sampled at the rising clock edge
  //   * read data is valid at the end of the following cycle only.  It goes straight into a register of the
  //     core, without a gate in between: the address of cycle n gives data to work with in cycle n+2.  A
  //     stage that cannot take the data must issue the address again.
  //   * 1RW: en && !we reads, en && we writes the groups selected by wmask;
  //     read data after a write is never used
  //   * 1R1W: the core never reads and writes the same word in one cycle
  //   * contents after power-up may be random: valid bits are flip-flops, the BTB is cleared by the core
  //
  //   port       macros  words x bits            type  write mask
  //   ic_tag       1       64 x  8*TAG_W (224)   1RW   per way
  //   ic_dat      2x8     128 x 128              1RW   none     [bank][way]
  //   dc_tag      2x2      64 x  4*DTG_W (80)    1RW   per way  [copy], one for each load port
  //   dc_dat      2x8     256 x 128              1RW   per byte [copy][way]
  //   stlb         1      128 x  4*STLB_EW (280) 1RW   per way
  //   btb         2x2     BTB_SETS (512) x BTB_EW (59)  1R1W  none  [bank][way]
  //   bht          2     2048 x   8              1R1W  per 2-bit counter  [bank]
  //   tage        2x6     512 x  16              1R1W  none     [bank][table]
  //
  // This is for `LV_ISSUE = 4, which fetches 32 bytes from two banks.  With a fetch of 16 bytes ic_dat has one bank of 256 words,
  // btb and bht have one bank of the size above, and tage has one bank with 4 tables.  With one load port there is one copy of dc_*.
  // With 4 ways in the D-cache (1 and 2 issues) a copy has one dc_tag and 4 dc_dat, with 16 ways 4 and 16.
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic              v;       // cleared by the core itself after reset
    logic [BTB_TW-1:0] tag;
    logic [2:0]        off;
    brty_e             ty;
    logic [VAW-1:1]    target;
  } btbe_t;
  localparam int unsigned BTB_EW  = $bits(btbe_t);

  localparam int unsigned STLB_IW = $clog2(STLB_SETS);
  typedef struct packed {
    logic [26-STLB_IW:0] tag;
    logic [ASIDW-1:0]    asid;
    logic                g;
    logic [27:0]         ppn;
    logic                u,    r, w, x, d;
  } stlbe_t;
  localparam int unsigned STLB_EW = $bits(stlbe_t);

  typedef struct packed {
    logic                          en,    we;
    logic [IC_WAYS-1:0]            wmask;
    logic [SET_W-1:0]              addr;
    logic [IC_WAYS-1:0][TAG_W-1:0] wdata;
  } ic_tag_req_t;
  typedef struct packed {
    logic [FSB-1:0][IC_WAYS-1:0]   en;     // [bank][way]
    logic                          we;
    logic [FSB-1:0][SET_W+1-FSW:0] addr;   // {set, 16-byte beat}, without the bank
    logic [127:0]                  wdata;  // common to all ways
  } ic_dat_req_t;
  typedef struct packed {
    logic                          en,    we;
    logic [DC_WAYS-1:0]            wmask;
    logic [SET_W-1:0]              addr;
    logic [DC_WAYS-1:0][DTG_W-1:0] wdata;
  } dc_tag_req_t;
  typedef struct packed {
    logic [DC_WAYS-1:0] en,    we;  // [way]
    logic [15:0]        wmask;
    logic [SET_W+1:0]   addr;       // {set, 16-byte beat}
    logic [127:0]       wdata;
  } dc_dat_req_t;
  typedef struct packed {
    logic                              en,    we;
    logic [STLB_WAYS-1:0]              wmask;
    logic [STLB_IW-1:0]                addr;
    logic [STLB_WAYS-1:0][STLB_EW-1:0] wdata;
  } stlb_req_t;
  typedef struct packed {
    logic                       ren;
    logic [FSB-1:0][BTB_IW-1:0] raddr;  // [bank]
    logic [FSB-1:0][1:0]        wen;    // [bank][way]
    logic [BTB_IW-1:0]          waddr;
    logic [BTB_EW-1:0]          wdata;
  } btb_req_t;
  typedef struct packed {
    logic                       ren;
    logic [FSB-1:0][BHT_IW-1:0] raddr;
    logic [FSB-1:0]             wen;
    logic [3:0]                 wmask;
    logic [BHT_IW-1:0]          waddr;
    logic [7:0]                 wdata;
  } bht_req_t;

  typedef struct packed {
    logic                                ren;
    logic [FSB-1:0][TG_N-1:0][TG_IW-1:0] raddr;
    logic [FSB-1:0][TG_N-1:0]            wen;
    logic [TG_N-1:0][TG_IW-1:0]          waddr;
    tge_t [TG_N-1:0]                     wdata;
  } tage_req_t;

  typedef logic [IC_WAYS-1:0][TAG_W-1:0] ic_tag_rd_t;
  typedef logic [FSB-1:0][IC_WAYS-1:0][127:0] ic_dat_rd_t;
  typedef logic [DC_WAYS-1:0][DTG_W-1:0] dc_tag_rd_t;
  typedef logic [DC_WAYS-1:0][127:0] dc_dat_rd_t;
  typedef logic [STLB_WAYS-1:0][STLB_EW-1:0] stlb_rd_t;
  typedef logic [FSB-1:0][1:0][BTB_EW-1:0] btb_rd_t;
  typedef logic [FSB-1:0][3:0][1:0] bht_rd_t;
  typedef tge_t [FSB-1:0][TG_N-1:0] tage_rd_t;

  // --------------------------------------------------------------------------
  // Decoded micro-op
  // --------------------------------------------------------------------------
  typedef struct packed {
    vpc_t pc;
    logic rvc;
    logic [31:0] inst;  // expanded instruction (raw bits for tval if illegal)
    fu_e fu;
    logic [5:0] op;
    logic w;  // 32-bit operation
    logic fmt;  // FP format, 1 for double precision; of the other side if one is half precision
    logic fmt2;  // FP source format of FCVT.x.y
    logic [2:0] rm;
    logic [4:0] rs1, rs2, rs3, rd;
    logic rs1_v, rs2_v, rs3_v, rd_v;
    logic rs1_fp, rs2_fp, rd_fp;
    logic use_imm;
    logic use_pc;
    logic [31:0] imm;
    logic is_jal;
    logic is_xret;  // MRET/SRET
    logic xret_m;
    logic flush;  // refetch after commit
    logic snap;  // needs a rename checkpoint
    brty_e ty;
    logic exc;
    logic [4:0] cause;
    logic tval_p2;  // fetch fault in second halfword
    logic bogus;  // prediction marker inside the instruction
    logic late;  // the BTB does not have it, but if it is a conditional branch, it is predicted taken
    brinfo_t bi;
  } dec_t;

  // Renamed micro-op
  typedef struct packed {
    dec_t           d;
    logic [PRW-1:0] ps1,  ps2,  ps3;
    logic [PRW-1:0] pd,   pold;
    logic [SNW-1:0] snap;
  } ren_t;

  // --------------------------------------------------------------------------
  // Wakeup and result buses
  // --------------------------------------------------------------------------
  // ldv : unconfirmed loads that a value depends on, as seen in the *next* cycle: one
  // shift register for each load port.  A load that turns out not to deliver raises
  // the cancel bit of its port when it has reached the last position.
  localparam int unsigned LDVD = 3;
  localparam int unsigned LDVW = NLP * LDVD;
  function automatic logic [LDVW-1:0] ldv_new(input int unsigned p);
    return LDVW'(1) << (p * LDVD);
  endfunction
  function automatic logic [LDVW-1:0] ldv_age(input logic [LDVW-1:0] l);
    for (int p = 0; p < NLP; p++) ldv_age[p*LDVD+:LDVD] = l[p*LDVD+:LDVD] << 1;
  endfunction
  function automatic logic ldv_hit(input logic [LDVW-1:0] l, input logic [NLP-1:0] cn);
    ldv_hit = 1'b0;
    for (int p = 0; p < NLP; p++) ldv_hit |= cn[p] & l[p*LDVD+LDVD-1];
  endfunction
  typedef struct packed {
    logic            v;
    ptag_t           tag;
    logic [LDVW-1:0] ldv;
  } wake_t;

  typedef struct packed {
    logic           v;
    logic [PRW-1:0] p;
    logic [63:0]    data;
  } wbus_t;

  // wakeups and integer register write ports: ALUs, loads, long latency; behind them the wakeup of the FPU
  localparam int unsigned X_LD = NIQ;
  localparam int unsigned X_LG = NIQ + NLP;
  localparam int unsigned X_FP = NIQ + NLP + 1;
  localparam int unsigned NWK  = NIQ + NLP + 1 + NFP;
  localparam int unsigned NWI  = NIQ + NLP + 1;
  localparam int unsigned NWF  = NFP + NLP;      // FP register write ports: FP pipes, loads
  localparam int unsigned NWR  = NWI + NWF;

  // --------------------------------------------------------------------------
  // Control signals of the integer ALU, decoded one stage before the operation
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic w;  // 32-bit result
    logic zx, sub;  // adder: zero-extend a, subtract
    logic [3:0] shn;  // adder: shift a left by 0..3, one-hot
    logic left, arith, rot;  // shifter
    logic clz;  // count from the top
    logic inv, bit1;  // logic unit: invert operand b, operand b is a single bit
    logic uns, max, min, czeqz, cznez;
    logic lt, bext, cnt, sxb, sxh, zxh, orcb, rev8;
    logic r_sum, r_sh, r_and, r_or, r_xor, r_b, r_x;  // result
  } aluc_t;
  function automatic aluc_t alu_dec(input logic [5:0] op, input logic w);
    aluc_t c;
    c = '0;
    c.w = w;
    c.shn = 4'b0001;
    case (op)
      ALU_ADD:   c.r_sum = 1'b1;
      ALU_ADDUW: begin
        c.r_sum = 1'b1;
        c.zx = 1'b1;
      end
      ALU_SH1ADD: begin
        c.r_sum = 1'b1;
        c.shn   = 4'b0010;
      end
      ALU_SH2ADD: begin
        c.r_sum = 1'b1;
        c.shn   = 4'b0100;
      end
      ALU_SH3ADD: begin
        c.r_sum = 1'b1;
        c.shn   = 4'b1000;
      end
      ALU_SH1ADDUW: begin
        c.r_sum = 1'b1;
        c.shn = 4'b0010;
        c.zx = 1'b1;
      end
      ALU_SH2ADDUW: begin
        c.r_sum = 1'b1;
        c.shn = 4'b0100;
        c.zx = 1'b1;
      end
      ALU_SH3ADDUW: begin
        c.r_sum = 1'b1;
        c.shn = 4'b1000;
        c.zx = 1'b1;
      end
      ALU_SUB: begin
        c.r_sum = 1'b1;
        c.sub   = 1'b1;
      end
      ALU_SLT: begin
        c.lt  = 1'b1;
        c.sub = 1'b1;
      end
      ALU_SLTU: begin
        c.lt  = 1'b1;
        c.sub = 1'b1;
        c.uns = 1'b1;
      end
      ALU_MAX: begin
        c.max = 1'b1;
        c.sub = 1'b1;
      end
      ALU_MAXU: begin
        c.max = 1'b1;
        c.sub = 1'b1;
        c.uns = 1'b1;
      end
      ALU_MIN: begin
        c.min = 1'b1;
        c.sub = 1'b1;
      end
      ALU_MINU: begin
        c.min = 1'b1;
        c.sub = 1'b1;
        c.uns = 1'b1;
      end
      ALU_SLL: begin
        c.r_sh = 1'b1;
        c.left = 1'b1;
      end
      ALU_SLLIUW: begin
        c.r_sh = 1'b1;
        c.left = 1'b1;
        c.zx   = 1'b1;
      end
      ALU_SRL:   c.r_sh = 1'b1;
      ALU_SRA: begin
        c.r_sh  = 1'b1;
        c.arith = 1'b1;
      end
      ALU_ROL: begin
        c.r_sh = 1'b1;
        c.rot  = 1'b1;
        c.left = 1'b1;
      end
      ALU_ROR: begin
        c.r_sh = 1'b1;
        c.rot  = 1'b1;
      end
      ALU_AND:   c.r_and = 1'b1;
      ALU_OR:    c.r_or = 1'b1;
      ALU_XOR:   c.r_xor = 1'b1;
      ALU_ANDN: begin
        c.r_and = 1'b1;
        c.inv   = 1'b1;
      end
      ALU_ORN: begin
        c.r_or = 1'b1;
        c.inv  = 1'b1;
      end
      ALU_XNOR: begin
        c.r_xor = 1'b1;
        c.inv   = 1'b1;
      end
      ALU_BCLR: begin
        c.r_and = 1'b1;
        c.bit1  = 1'b1;
        c.inv   = 1'b1;
      end
      ALU_BINV: begin
        c.r_xor = 1'b1;
        c.bit1  = 1'b1;
      end
      ALU_BSET: begin
        c.r_or = 1'b1;
        c.bit1 = 1'b1;
      end
      ALU_BEXT: begin
        c.bext = 1'b1;
        c.bit1 = 1'b1;
      end
      ALU_LUI:   c.r_b = 1'b1;
      ALU_CLZ: begin
        c.cnt = 1'b1;
        c.clz = 1'b1;
      end
      ALU_CTZ:   c.cnt = 1'b1;
      ALU_SEXTB: c.sxb = 1'b1;
      ALU_SEXTH: c.sxh = 1'b1;
      ALU_ZEXTH: c.zxh = 1'b1;
      ALU_ORCB:  c.orcb = 1'b1;
      ALU_REV8:  c.rev8 = 1'b1;
      ALU_CZEQZ: c.czeqz = 1'b1;
      ALU_CZNEZ: c.cznez = 1'b1;
      default:   ;
    endcase
    return c;
  endfunction

  // --------------------------------------------------------------------------
  // Issue queue payloads
  // --------------------------------------------------------------------------
  typedef struct packed {
    fu_e            fu;
    logic [5:0]     op;
    logic           w;
    logic           use_imm;
    logic           use_pc;
    logic [31:0]    imm;
    vpc_t           pc;
    logic           rvc;
    logic [SNW-1:0] snap;
    logic           rd_v;
    logic [PRW-1:0] pd;
  } intp_t;

  typedef struct packed {
    fu_e            fu;
    logic [5:0]     op;
    logic           w;
    logic [11:0]    imm;
    logic           rd_v;
    logic           rd_fp;
    logic [PRW-1:0] pd;
    lqt_t           lq;
    sqt_t           sq;
    logic           dep;    // predicted to depend on an older store

    logic [SQ_W-1:0] dlo, dhi;  // ... at these distances, minus one: from, to (DEP_ON)
  } memp_t;

  typedef struct packed {
    logic [5:0]          op;
    logic                fmt;
    logic                fmt2;
    logic [2:0]          rm;
    logic                rd_fp;
    logic [PRW-1:0]      pd;
    logic [FP_LAT_MAX:2] lat;    // latency, one-hot; zero for divisions
  } fpp_t;

  // --------------------------------------------------------------------------
  // Exception report
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic        v;
    rob_t        rob;
    logic [4:0]  cause;
    logic [63:0] tval;
  } excrep_t;

  // --------------------------------------------------------------------------
  // MMU
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [27:0]      ppn;                  // PAW-12
    logic             u,    r, w, x, d, g;
    logic [1:0]       lvl;                  // 0: 4K, 1: 2M, 2: 1G
    logic             nap;                  // 64K (Svnapot), with lvl = 0
    logic             nc;                   // not cacheable (Svpbmt)
    logic [ASIDW-1:0] asid;
    logic [26:0]      vpn;
  } tlbe_t;

  typedef struct packed {
    logic [1:0]       prv;   // effective privilege of data accesses
    logic             sum;
    logic             mxr;
    logic             vm;    // translation active
    logic [1:0]       pm;    // pointer masking of data accesses, see pmm_fit
    logic [ASIDW-1:0] asid;
    logic [43:0]      ppn;
  } vmctx_t;

  // Pointer masking (Smmpm, Smnpm, Ssnpm): the field PMM of mseccfg, menvcfg and senvcfg.  0: off, 2: the upper 7 bits of an
  // address are ignored, 3: the upper 16.  1 is reserved and becomes 0.  So bit 1 stands for address bits 63:57 and bit 0 for 56:48.
  function automatic logic [1:0] pmm_fit(input logic [1:0] v);
    return {v[1], v[1] & v[0]};
  endfunction

  typedef enum logic [1:0] {
    ACC_X = 2'd0,
    ACC_R = 2'd1,
    ACC_W = 2'd2
  } acc_e;

  // One entry of the physical memory protection, decoded.  Without 'napot' and 'tor' it is off.
  typedef struct packed {
    logic            l,     x,   w, r;
    logic            napot, tor;
    logic [PAW-1:12] addr;
    logic [PAW-1:12] mask;              // napot: address bits inside the region
  } pmpe_t;

  function automatic logic perm_ok(input tlbe_t e, input logic [1:0] acc, input logic [1:0] prv,
                                   input logic sum, input logic mxr);
    logic u_ok, a_ok;
    if (acc == ACC_X) u_ok = (prv == PRV_U) ? e.u : ~e.u;
    else u_ok = (prv == PRV_U) ? e.u : (~e.u | sum);
    case (acc)
      ACC_X:   a_ok = e.x;
      ACC_R:   a_ok = e.r | (mxr & e.x);
      default: a_ok = e.w & e.d;
    endcase
    return u_ok & a_ok;
  endfunction

  // --------------------------------------------------------------------------
  // AXI4 (128-bit data, 40-bit address, 4-bit ID, 5 bits with 16 miss registers)
  //   ID[3:2]: 00 D-cache, 01 I-cache, 10 uncached, 11 D-cache as well;  ID[1:0]: number of the buffer
  // The miss registers 0 to 3 and the evict buffers have the IDs 0 to 3, the miss registers 4 to 7 the IDs 12 to 15; bit 4 is
  // bit 3 of the number.  At most one read and one write with a given ID are open.
  // --------------------------------------------------------------------------
  localparam int unsigned AXI_DW = 128;
  localparam int unsigned AXI_IDW = (NMSHR > 8) ? MSW + 1 : 4;
  localparam logic [1:0] AXID_I = 2'b01, AXID_U = 2'b10;
  typedef logic [AXI_IDW-1:0] axid_t;
  function automatic axid_t axid_d(
      input logic [MSW-1:0] k
  );  // ID of the miss register or evict buffer k
    logic [3:0] n;
    n = 4'(k);
    return AXI_IDW'({n[3], n[2], n[2], n[1:0]});
  endfunction
  function automatic logic axid_is_d(input axid_t i);
    return i[3] == i[2];
  endfunction
  function automatic logic [MSW-1:0] axid_dn(input axid_t i);
    logic [4:0] n;
    n = 5'(i);
    return MSW'({n[4:3], n[1:0]});
  endfunction

  // --------------------------------------------------------------------------
  // Commit trace (simulation and performance counters)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic           v;
    logic [63:0]    pc;
    logic [31:0]    inst;
    logic           rvc;
    logic           rd_v;
    logic           rd_fp;
    logic [4:0]     rd;
    logic [PRW-1:0] pd;
  } trace_t;

endpackage
