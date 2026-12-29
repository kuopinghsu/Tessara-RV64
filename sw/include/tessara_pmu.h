/*
 * Copyright 2026 Kuoping Hsu
 * SPDX-License-Identifier: Apache-2.0
 *
 * Performance monitoring of Tessara-RV64: the events and functions for programs in M mode
 *
 * PMU_EVENTS is the one list of the events outside of the RTL: X(number, name, unit, description).  C programs, the test bench
 * (sim/tb.cpp --events) and the tables for Linux perf are made from it; sim/check_events.py compares it with rtl/lv_pkg.sv.
 * unit: n events, c cycles, s slots of dispatch or instructions summed over the cycles
 */
#ifndef TESSARA_PMU_H
#define TESSARA_PMU_H

#define PMU_EVENTS(X) \
  X(  1, CYCLES,      c, "cycles") \
  X(  2, INSTRET,     n, "instructions that retire") \
  X(  3, BR_EXEC,     n, "branches and indirect jumps executed, also on a wrong path") \
  X(  4, BR_MISP,     n, "mispredicted branches and indirect jumps") \
  X(  5, IC_MISS,     n, "lines requested by the instruction cache") \
  X(  6, DC_MISS,     n, "lines requested by the data cache for loads, stores and page table walks") \
  X(  7, WALK,        n, "page table walks") \
  X(  8, LOAD,        n, "loads") \
  X(  9, STORE,       n, "stores, also SC, AMO and cbo.zero") \
  X( 10, FE_EMPTY,    c, "cycles without an instruction from the front end") \
  X( 11, DS_STALL,    c, "cycles in which an instruction waits for its queue") \
  X( 12, TRAP,        n, "traps") \
  X( 13, IRQ,         n, "interrupts") \
  X( 14, LD_CANCEL,   c, "cycles in which readers of a load are issued again") \
  X( 15, ORDER,       n, "restarts because the order of loads and stores was wrong") \
  X( 16, SLOTS,       s, "slots of dispatch outside of WFI") \
  X( 17, SLOTS_DISP,  s, "slots used by an instruction") \
  X( 18, SLOTS_FE,    s, "slots empty because the front end has not delivered") \
  X( 19, SLOTS_BE,    s, "slots empty because there is no room behind them") \
  X( 20, SLOTS_REC,   s, "slots empty because the pipeline starts again") \
  X( 21, SLOTS_MEM,   s, "part of SLOTS_BE: the oldest instruction is an unfinished load, or the store buffer is full") \
  X( 22, STARTED,     n, "instructions that leave the queues") \
  X( 23, MSHR_SUM,    s, "miss registers in use, summed over the cycles") \
  X( 24, BUS_RD_SUM,  s, "reads on the bus, summed over the cycles") \
  X( 25, BR_RET,      n, "branches and jumps that retire") \
  X( 26, BR_COND,     n, "conditional branches executed, also on a wrong path") \
  X( 27, FP_RET,      n, "instructions that retire and write an FP register") \
  X( 28, LD_MISS,     n, "loads that retire and have missed the data cache") \
  X( 29, LD_FWD,      n, "loads that retire with data of a waiting store") \
  X( 30, DTLB_LD,     n, "loads that retire and had no translation in the first-level TLB") \
  X( 31, RETURN,      n, "function returns that retire") \
  X( 32, FETCH,       n, "blocks from the instruction cache") \
  X( 33, IC_PF,       n, "lines that the instruction cache requests in advance") \
  X( 34, IC_WAIT,     c, "cycles in which the fetch waits for its line") \
  X( 35, IC_NOBUF,    c, "cycles in which a miss of the fetch finds no fill buffer") \
  X( 36, IB_FULL,     c, "cycles in which the fetch waits for room in the instruction buffer") \
  X( 37, ITLB_MISS,   n, "fetches without a translation in the first-level TLB") \
  X( 38, ITLB_WAIT,   c, "cycles in which the fetch waits for a translation") \
  X( 39, PRED_FIX,    n, "fetches whose successor is predicted one cycle late") \
  X( 40, DEC_REDIR,   n, "corrections of the prediction by the decode stage") \
  X( 41, BTB_MISS,    n, "mispredicted because the branch target buffer had no entry; a conditional branch only if the direction tables did not call it taken either") \
  X( 42, MISP_DIR,    n, "mispredicted conditional branches") \
  X( 43, MISP_RET,    n, "mispredicted returns") \
  X( 44, MISP_IND,    n, "other mispredicted indirect jumps") \
  X( 48, START_0,     c, "cycles in which no instruction starts") \
  X( 49, START_1,     c, "cycles in which 1 instruction starts") \
  X( 50, START_2,     c, "cycles in which 2 instructions start") \
  X( 51, START_3,     c, "cycles in which 3 instructions start") \
  X( 52, START_4,     c, "cycles in which 4 instructions start") \
  X( 53, START_5,     c, "cycles in which 5 or more instructions start") \
  X( 54, ROB_FULL,    c, "cycles in which an instruction waits for the reorder buffer") \
  X( 55, IQI_FULL,    c, "cycles in which an instruction waits for an integer queue") \
  X( 56, IQM_FULL,    c, "cycles in which an instruction waits for the memory queue") \
  X( 57, IQF_FULL,    c, "cycles in which an instruction waits for the FP queue") \
  X( 58, LQ_FULL,     c, "cycles in which an instruction waits for the load queue") \
  X( 59, SQ_FULL,     c, "cycles in which an instruction waits for the store queue") \
  X( 60, NO_REG,      c, "cycles in which an instruction waits for a physical register") \
  X( 61, NO_SNAP,     c, "cycles in which a branch waits for a checkpoint of the rename maps, or because others of its cycle took them") \
  X( 62, DIV_BUSY,    c, "cycles in which the integer divider works") \
  X( 63, FDIV_BUSY,   c, "cycles in which the FP divider works") \
  X( 64, LD_RETRY,    n, "loads that start again from the load queue") \
  X( 65, LD_WAIT_ST,  n, "attempts of loads that cannot take the data of an older store (not there yet, not all bytes, or another page), or that wait for a fence, lr, sc, atomic or cache-block instruction before them") \
  X( 66, LD_WAIT_STA, n, "attempts of loads that have to wait for the addresses of older stores") \
  X( 67, MISS_WAIT,   n, "attempts of misses that find all miss registers in use") \
  X( 68, DTLB_ST,     n, "stores that retire and had no translation in the first-level TLB") \
  X( 69, STLB_I,      n, "translations from the second-level TLB for fetches") \
  X( 70, STLB_D,      n, "translations from the second-level TLB for loads and stores") \
  X( 71, WALK_I,      n, "page table walks for fetches") \
  X( 72, WALK_D,      n, "page table walks for loads and stores") \
  X( 73, WALK_CYC,    c, "cycles of page table walks") \
  X( 74, DC_MISS_ST,  n, "part of DC_MISS for stores") \
  X( 75, DC_PF,       n, "lines that the data cache requests in advance") \
  X( 76, DC_PF_USE,   n, "lines requested in advance that the program has reached") \
  X( 77, DC_WB,       n, "lines written back") \
  X( 78, SB_FULL,     c, "cycles in which a committed store waits for the store buffer") \
  X( 79, SB_JOIN,     n, "stores that join an entry of the store buffer") \
  X( 80, MSHR_BUSY,   c, "cycles with a miss register in use") \
  X( 81, MSHR_FULL,   c, "cycles with all miss registers in use") \
  X( 82, EVB_FULL,    c, "cycles with all evict buffers in use") \
  X( 83, BUS_RD,      n, "reads on the bus") \
  X( 84, BUS_RD_I,    n, "reads on the bus: lines for the instruction cache") \
  X( 85, BUS_RD_D,    n, "reads on the bus: lines for the data cache") \
  X( 86, UC_RD,       n, "reads on the bus that are not cached") \
  X( 87, BUS_RBEAT,   n, "beats of read data") \
  X( 88, BUS_RD_BUSY, c, "cycles with a read on the bus") \
  X( 89, BUS_AR_WAIT, c, "cycles in which a read request waits for the bus") \
  X( 90, BUS_WR,      n, "writes on the bus") \
  X( 91, UC_WR,       n, "writes on the bus that are not cached") \
  X( 92, BUS_WBEAT,   n, "beats of write data") \
  X( 93, BUS_W_WAIT,  c, "cycles in which a write request, or data behind their request, wait for the bus") \
  X( 96, NO_RET,      c, "cycles in which no instruction retires") \
  X( 97, ROB_EMPTY,   c, "cycles without an instruction in the reorder buffer") \
  X( 98, HEAD_LD,     c, "cycles in which the oldest instruction is an unfinished load") \
  X( 99, PAGE_FAULT,  n, "page faults") \
  X(100, AMO,         n, "LR, SC and AMO") \
  X(101, SC_FAIL,     n, "SC without success") \
  X(102, FENCE,       n, "FENCE instructions that retire") \
  X(103, CSR,         n, "CSR instructions") \
  X(104, WFI_CYC,     c, "cycles in WFI") \
  X(105, RESTART,     n, "restarts behind an instruction that changes the state of the machine") \
  X(106, SFENCE,      n, "SFENCE.VMA and SFENCE.INVAL.IR") \
  X(107, FENCE_I,     n, "FENCE.I") \
  X(108, XRET,        n, "MRET and SRET") \
  X(109, INT_WAIT,    c, "cycles in which an interrupt waits until it is taken") \
  X(110, CBO,         n, "cache-block operations that retire")

#ifndef __ASSEMBLER__
#define PMU_X_(n, name, unit, text) PMU_##name = n,
enum pmu_event { PMU_EVENTS(PMU_X_) };
#undef PMU_X_

/* bits of mhpmevent */
#define PMU_OF   (1ull << 63)
#define PMU_MINH (1ull << 62)
#define PMU_SINH (1ull << 61)
#define PMU_UINH (1ull << 60)

#ifdef __riscv
#include <stdint.h>
#define PMU_CSR_(op, csr, v) __asm__ volatile(#op " " #csr ", %0" : : "rK"((uint64_t)(v)))
#define PMU_ALL_(F) F(3) F(4) F(5) F(6) F(7) F(8) F(9) F(10) F(11) F(12) F(13) F(14) F(15) F(16) F(17) F(18) F(19) F(20) F(21) F(22) \
  F(23) F(24) F(25) F(26) F(27) F(28) F(29) F(30) F(31)

/* counter c (3 to 31) counts event ev from zero on; flags: PMU_MINH ... */
static inline void pmu_start(unsigned c, uint64_t ev, uint64_t flags) {
  __asm__ volatile("csrs mcountinhibit, %0" : : "r"(1ul << c));
  switch (c) {
#define PMU_S_(i) case i: PMU_CSR_(csrw, mhpmevent##i, ev | flags); PMU_CSR_(csrw, mhpmcounter##i, 0); break;
    PMU_ALL_(PMU_S_)
#undef PMU_S_
  }
  __asm__ volatile("csrc mcountinhibit, %0" : : "r"(1ul << c));
}
static inline uint64_t pmu_read(unsigned c) {
  uint64_t v = 0;
  switch (c) {
#define PMU_R_(i) case i: __asm__ volatile("csrr %0, mhpmcounter" #i : "=r"(v)); break;
    PMU_ALL_(PMU_R_)
#undef PMU_R_
  }
  return v;
}
/* stop and go on: one bit for each counter, bit 0 cycle, bit 2 instret */
static inline void pmu_stop(uint64_t mask) { __asm__ volatile("csrs mcountinhibit, %0" : : "r"(mask)); }
static inline void pmu_go(uint64_t mask) { __asm__ volatile("csrc mcountinhibit, %0" : : "r"(mask)); }
/* how many counters there are, for the first use: the event field of the others reads as zero.  The events are zero afterwards. */
static inline unsigned pmu_counters(void) {
  unsigned n = 0;
  uint64_t v;
#define PMU_N_(i) __asm__ volatile("csrw mhpmevent" #i ", %1\n\tcsrrw %0, mhpmevent" #i ", x0" : "=&r"(v) : "r"(127ul)); n += v != 0;
  PMU_ALL_(PMU_N_)
#undef PMU_N_
  return n;
}
#endif /* __riscv */
#endif /* __ASSEMBLER__ */
#endif
