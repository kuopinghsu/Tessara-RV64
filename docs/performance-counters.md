# Performance counters

The performance monitoring unit counts what happens in the core while a program runs, without changing its speed. It shows what limits a program:
branches, the front end, the caches, the memory, or the width of the core.

* 8 event counters with 64 bits, `mhpmcounter3` to `mhpmcounter10`, beside `cycle` and `instret`. `LV_HPM_N` sets their number, 1 to 29; the others read as zero.
* [105 events](#events). Each counter can count each of them.
* Filters by mode (M, S, U) for each counter, also for `cycle` and `instret` (Sscofpmf, Smcntrpmf).
* An interrupt when a counter passes zero (Sscofpmf), so that a profiler can take samples.

## Registers

| Register | Use |
|---|---|
| `mhpmevent3` ... `mhpmevent31` | bits 6 to 0: number of the event, 0 for none. Bits 62, 61, 60: do not count in M, S, U mode. Bit 63: the counter has passed zero |
| `mhpmcounter3` ... `mhpmcounter31` | the counters. `hpmcounter3` ... are the same ones for S and U mode, if `mcounteren` and `scounteren` allow it |
| `mcyclecfg`, `minstretcfg` | bits 62, 61, 60: `cycle` and `instret` do not count in M, S, U mode |
| `mcountinhibit` | one bit for each counter that stops it: bit 0 `cycle`, bit 2 `instret`, bit 3 `mhpmcounter3` and so on |
| `scountovf` | bit 63 of the event registers for S mode, only of the counters that `mcounteren` allows |

* If bit 63 was clear before the counter passed zero, interrupt 13 becomes pending. Software sets the counter to minus the number of events up to the next
  sample and clears the bit.
* `DTLB_ST`, `FENCE` and `cbo.zero` in `CBO` are counted one per cycle. With 2 and 4 issues several of them can retire together: if a trap or a return follows at once, the last ones
  count for the mode behind it. The total is right.
* An event counts in the mode in which it has happened, but reaches the counter a few cycles later. If the last ones of a short program matter, put a `fence` and
  some instructions between the program and the stop of the counter, as the macro `settle` in `sw/tests/pmu.S` does.
* Nothing counts in debug mode.

## What limits a program

**Slots.** The core can dispatch 1, 2 or 4 instructions in each cycle (`LV_ISSUE`). Each of these places, a *slot*, is either used or lost, and a lost slot has exactly one
reason:

| Events | Meaning | Where to look next |
|---|---|---|
| `SLOTS` | all slots: width x cycles, without the time in `wfi` | |
| `SLOTS_DISP` | an instruction was dispatched | more than `INSTRET` means work on a wrong path |
| `SLOTS_FE` | the front end had nothing to deliver | `IC_WAIT`, `IC_MISS`, `ITLB_WAIT`, `PRED_FIX`, `DEC_REDIR` |
| `SLOTS_REC` | the pipeline starts again, after a mispredicted branch most of all | `BR_MISP` with `MISP_DIR`, `MISP_RET`, `MISP_IND`, `BTB_MISS`; `ORDER`, `RESTART`, `TRAP` |
| `SLOTS_BE` | there was an instruction, but no room for it in the queues | the next line, and `ROB_FULL`, `IQI_FULL`, `IQM_FULL`, `IQF_FULL`, `LQ_FULL`, `SQ_FULL`, `NO_REG`, `NO_SNAP` |
| `SLOTS_MEM` | the part of `SLOTS_BE` in which the oldest instruction is a load that has no data yet, or the store buffer is full | `LD_MISS`, `DC_MISS`, `DTLB_LD`, `SB_FULL`, `MSHR_FULL`, `EVB_FULL` |

`SLOTS` = `SLOTS_DISP` + `SLOTS_FE` + `SLOTS_REC` + `SLOTS_BE` in every cycle.

Several of the events for full queues can be true in the same cycle, so they do not add up to `SLOTS_BE`. `IQI_FULL`, `IQM_FULL` and `IQF_FULL` also count when a group has more
instructions for a queue than it takes in one cycle (`LV_IQ_INT_E`, `LV_IQ_MEM_E`, `LV_IQ_FP_E`).

**Example.** The 12 programs of [benchmarks.md](benchmarks.md) with 4 issues, from `make bench BENCH_ARGS="--events"`. The test bench counts from the reset to the end, with
the start of the program and the check of its result, so the short programs have a lower IPC here than in that document:

| Program | used | new start | front end | memory | queues full | IPC |
|---|--:|--:|--:|--:|--:|--:|
| coremark -O2 | 64 % | 3 % | 3 % | 10 % | 19 % | 2.45 |
| coremark -O3 | 62 % | 3 % | 4 % | 10 % | 20 % | 2.36 |
| dhrystone | 59 % | 1 % | 4 % | 8 % | 28 % | 2.34 |
| median | 41 % | 28 % | 14 % | 7 % | 10 % | 1.02 |
| multiply | 72 % | 5 % | 11 % | 4 % | 7 % | 2.85 |
| qsort | 46 % | 30 % | 20 % | 2 % | 2 % | 1.06 |
| rsort | 51 % | 1 % | 1 % | 19 % | 28 % | 2.00 |
| towers | 31 % | 13 % | 16 % | 16 % | 25 % | 0.95 |
| vvadd | 43 % | 20 % | 16 % | 17 % | 5 % | 1.54 |
| memcpy | 34 % | 4 % | 4 % | 43 % | 15 % | 1.34 |
| mm | 33 % | 1 % | 1 % | 2 % | 63 % | 1.30 |
| spmv | 51 % | 19 % | 4 % | 13 % | 13 % | 1.48 |

![Share of the dispatch slots that each program uses, and the reasons for the lost ones](slots.png)

* `median`, `qsort`, `vvadd` and `spmv` lose 19 to 30 % to wrong predictions, and three of them 14 to 20 % more in the front end, which has to fetch the right path then. A better branch
  prediction would help them, a wider core would not.
* `memcpy` waits for the memory. `mm` waits for its own multiplications and additions: the queues are full of instructions that need the result of an earlier one.
* CoreMark uses 64 % of the slots, `multiply` 72 %. IPC is lower than the used slots times 4, because some of these instructions are on a wrong path: few in
  CoreMark, about 40 % in `qsort` and `median`.

**Memory.** Some events are sums over the cycles, so that a division gives an average:

| Question | Events |
|---|---|
| How many misses are open at the same time? | `MSHR_SUM` / `MSHR_BUSY` |
| How many reads are open on the bus at the same time? | `BUS_RD_SUM` / `BUS_RD_BUSY` |
| How long does a read take? | `BUS_RD_SUM` / `BUS_RD` cycles |
| How good is the prefetcher? | `DC_PF_USE` / `DC_PF` of its lines are reached by the program |
| Would more miss registers help? | `MISS_WAIT`, `MSHR_FULL`; the sizes are options, see [interfaces.md](interfaces.md#options) |

## How to use them

In M mode, for example in a program for the simulator:

```c
#include "tessara_pmu.h"

pmu_start(3, PMU_SLOTS, 0);
pmu_start(4, PMU_SLOTS_DISP, 0);
pmu_start(5, PMU_BR_MISP, PMU_MINH);          // not in M mode
work();
pmu_stop(~0ul);
uint64_t slots = pmu_read(3), used = pmu_read(4);
```

* In the simulator the test bench adds up all events on its own, without any change of the program: `build/obj/Vtb_top --events program.elf` prints them at the end, and
  `make bench BENCH_ARGS="--cosim --events"` shows for each benchmark where its slots have gone and writes all events to `build/bench/NAME.log`.
* Linux: OpenSBI takes the numbers of the events from the device tree, `linux/tessara_rv64.dts` is an example. `perf stat -e cycles,instructions,branch-misses` uses the general names,
  `perf stat -e r12` an event by its number (hexadecimal, 0x12 = 18).
* `sim/check_events.py --json tessara.json` writes the list for `tools/perf/pmu-events` of Linux.

## Events

*(sum)* marks an event that adds up a number of things in each cycle; the others count events, or cycles if the text says so.

Numbers 1 to 15 are the same as in the versions with four counters.

<!-- events 1 15 -->
| | Name | Counts |
|--:|---|---|
| 1 | `CYCLES` | cycles |
| 2 | `INSTRET` | instructions that retire |
| 3 | `BR_EXEC` | branches and indirect jumps executed, also on a wrong path |
| 4 | `BR_MISP` | mispredicted branches and indirect jumps |
| 5 | `IC_MISS` | lines requested by the instruction cache |
| 6 | `DC_MISS` | lines requested by the data cache for loads, stores and page table walks |
| 7 | `WALK` | page table walks |
| 8 | `LOAD` | loads |
| 9 | `STORE` | stores, also SC, AMO and cbo.zero |
| 10 | `FE_EMPTY` | cycles without an instruction from the front end |
| 11 | `DS_STALL` | cycles in which an instruction waits for its queue |
| 12 | `TRAP` | traps |
| 13 | `IRQ` | interrupts |
| 14 | `LD_CANCEL` | cycles in which readers of a load are issued again |
| 15 | `ORDER` | restarts because the order of loads and stores was wrong |
<!-- end -->

Slots, sums, and events that can happen several times in one cycle:

<!-- events 16 31 -->
| | Name | Counts |
|--:|---|---|
| 16 | `SLOTS` | slots of dispatch outside of WFI (sum) |
| 17 | `SLOTS_DISP` | slots used by an instruction (sum) |
| 18 | `SLOTS_FE` | slots empty because the front end has not delivered (sum) |
| 19 | `SLOTS_BE` | slots empty because there is no room behind them (sum) |
| 20 | `SLOTS_REC` | slots empty because the pipeline starts again (sum) |
| 21 | `SLOTS_MEM` | part of SLOTS_BE: the oldest instruction is an unfinished load, or the store buffer is full (sum) |
| 22 | `STARTED` | instructions that leave the queues |
| 23 | `MSHR_SUM` | miss registers in use, summed over the cycles (sum) |
| 24 | `BUS_RD_SUM` | reads on the bus, summed over the cycles (sum) |
| 25 | `BR_RET` | branches and jumps that retire |
| 26 | `BR_COND` | conditional branches executed, also on a wrong path |
| 27 | `FP_RET` | instructions that retire and write an FP register |
| 28 | `LD_MISS` | loads that retire and have missed the data cache |
| 29 | `LD_FWD` | loads that retire with data of a waiting store |
| 30 | `DTLB_LD` | loads that retire and had no translation in the first-level TLB |
| 31 | `RETURN` | function returns that retire |
<!-- end -->

Front end and predictions:

<!-- events 32 44 -->
| | Name | Counts |
|--:|---|---|
| 32 | `FETCH` | blocks from the instruction cache |
| 33 | `IC_PF` | lines that the instruction cache requests in advance |
| 34 | `IC_WAIT` | cycles in which the fetch waits for its line |
| 35 | `IC_NOBUF` | cycles in which a miss of the fetch finds no fill buffer |
| 36 | `IB_FULL` | cycles in which the fetch waits for room in the instruction buffer |
| 37 | `ITLB_MISS` | fetches without a translation in the first-level TLB |
| 38 | `ITLB_WAIT` | cycles in which the fetch waits for a translation |
| 39 | `PRED_FIX` | fetches whose successor is predicted one cycle late |
| 40 | `DEC_REDIR` | corrections of the prediction by the decode stage |
| 41 | `BTB_MISS` | mispredicted because the branch target buffer had no entry |
| 42 | `MISP_DIR` | mispredicted conditional branches |
| 43 | `MISP_RET` | mispredicted returns |
| 44 | `MISP_IND` | other mispredicted indirect jumps |
<!-- end -->

Dispatch, queues and execution:

<!-- events 48 63 -->
| | Name | Counts |
|--:|---|---|
| 48 | `START_0` | cycles in which no instruction starts |
| 49 | `START_1` | cycles in which 1 instruction starts |
| 50 | `START_2` | cycles in which 2 instructions start |
| 51 | `START_3` | cycles in which 3 instructions start |
| 52 | `START_4` | cycles in which 4 instructions start |
| 53 | `START_5` | cycles in which 5 or more instructions start |
| 54 | `ROB_FULL` | cycles in which an instruction waits for the reorder buffer |
| 55 | `IQI_FULL` | cycles in which an instruction waits for an integer queue |
| 56 | `IQM_FULL` | cycles in which an instruction waits for the memory queue |
| 57 | `IQF_FULL` | cycles in which an instruction waits for the FP queue |
| 58 | `LQ_FULL` | cycles in which an instruction waits for the load queue |
| 59 | `SQ_FULL` | cycles in which an instruction waits for the store queue |
| 60 | `NO_REG` | cycles in which an instruction waits for a physical register |
| 61 | `NO_SNAP` | cycles in which a branch waits for a checkpoint of the rename maps, or because others of its cycle took them |
| 62 | `DIV_BUSY` | cycles in which the integer divider works |
| 63 | `FDIV_BUSY` | cycles in which the FP divider works |
<!-- end -->

Loads, stores, translation and D-cache:

<!-- events 64 82 -->
| | Name | Counts |
|--:|---|---|
| 64 | `LD_RETRY` | loads that start again from the load queue |
| 65 | `LD_WAIT_ST` | attempts of loads that have to wait for the data of an older store |
| 66 | `LD_WAIT_STA` | attempts of loads that have to wait for the addresses of older stores |
| 67 | `MISS_WAIT` | attempts of misses that find all miss registers in use |
| 68 | `DTLB_ST` | stores that retire and had no translation in the first-level TLB |
| 69 | `STLB_I` | translations from the second-level TLB for fetches |
| 70 | `STLB_D` | translations from the second-level TLB for loads and stores |
| 71 | `WALK_I` | page table walks for fetches |
| 72 | `WALK_D` | page table walks for loads and stores |
| 73 | `WALK_CYC` | cycles of page table walks |
| 74 | `DC_MISS_ST` | part of DC_MISS for stores |
| 75 | `DC_PF` | lines that the data cache requests in advance |
| 76 | `DC_PF_USE` | lines requested in advance that the program has reached |
| 77 | `DC_WB` | lines written back |
| 78 | `SB_FULL` | cycles in which a committed store waits for the store buffer |
| 79 | `SB_JOIN` | stores that join an entry of the store buffer |
| 80 | `MSHR_BUSY` | cycles with a miss register in use |
| 81 | `MSHR_FULL` | cycles with all miss registers in use |
| 82 | `EVB_FULL` | cycles with all evict buffers in use |
<!-- end -->

Bus:

<!-- events 83 93 -->
| | Name | Counts |
|--:|---|---|
| 83 | `BUS_RD` | reads on the bus |
| 84 | `BUS_RD_I` | reads on the bus: lines for the instruction cache |
| 85 | `BUS_RD_D` | reads on the bus: lines for the data cache |
| 86 | `UC_RD` | reads on the bus that are not cached |
| 87 | `BUS_RBEAT` | beats of read data |
| 88 | `BUS_RD_BUSY` | cycles with a read on the bus |
| 89 | `BUS_AR_WAIT` | cycles in which a read request waits for the bus |
| 90 | `BUS_WR` | writes on the bus |
| 91 | `UC_WR` | writes on the bus that are not cached |
| 92 | `BUS_WBEAT` | beats of write data |
| 93 | `BUS_W_WAIT` | cycles in which a write request, or data behind their request, wait for the bus |
<!-- end -->

Retirement and special instructions:

<!-- events 96 110 -->
| | Name | Counts |
|--:|---|---|
| 96 | `NO_RET` | cycles in which no instruction retires |
| 97 | `ROB_EMPTY` | cycles without an instruction in the reorder buffer |
| 98 | `HEAD_LD` | cycles in which the oldest instruction is an unfinished load |
| 99 | `PAGE_FAULT` | page faults |
| 100 | `AMO` | LR, SC and AMO |
| 101 | `SC_FAIL` | SC without success |
| 102 | `FENCE` | FENCE instructions that retire |
| 103 | `CSR` | CSR instructions |
| 104 | `WFI_CYC` | cycles in WFI |
| 105 | `RESTART` | restarts behind an instruction that changes the state of the machine |
| 106 | `SFENCE` | SFENCE.VMA and SFENCE.INVAL.IR |
| 107 | `FENCE_I` | FENCE.I |
| 108 | `XRET` | MRET and SRET |
| 109 | `INT_WAIT` | cycles in which an interrupt waits until it is taken |
| 110 | `CBO` | cache-block operations that retire |
<!-- end -->

## How the events are tested

* `sw/tests/pmu.S` runs programs with a known number of each event and compares: exactly where the number is fixed, with a range where it depends on predictions or on the memory. Events of
  waiting are also compared in a program in which nothing waits.
  `sw/tests/hpm.S` tests the registers, the filters and the interrupt.
* In every simulation the test bench counts instructions, traps, starts, and transfers and waits on the bus on its own and compares them with the events of the core at the end. It also checks
  the sums, such as the one of the slots.
* An assertion checks in every cycle that each slot has one reason.
* Spike does not count events. In lockstep the values that a program reads come from the core.
* `sim/check_events.py` checks that `rtl/lv_pkg.sv`, `sw/include/tessara_pmu.h` and the tables above have the same numbers.
