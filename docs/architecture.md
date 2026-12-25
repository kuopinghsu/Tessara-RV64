# Architecture of the LV core

RV64IMAFDC with Zicsr, Zifencei, Zicntr, Zba, Zbb, Zbs, Zicond and Sstc; M, S and U mode;
Sv39 with 16-bit ASIDs. Two instructions per cycle are fetched, renamed, dispatched
and committed; up to five are issued (two integer, two memory, one FP). All sizes are parameters in `rtl/lv_pkg.sv`.

## Pipeline

```
F0 | F1 | F2 | (IB) | D | RN | DS | IS | RR | EX / M1 | M2 | M3 | M4
```

| Stage | Work | Files |
|-------|------|-------|
| F0 | next PC; addresses of BTB, direction tables and I-cache | `lv_frontend`, `lv_bpu` |
| F1 | access to these memories; ITLB; the next-block table chooses the next PC (a taken branch that it knows costs no bubble) | `lv_bpu`, `lv_tlb` |
| F2 | with the registered memory outputs: tag comparison, way select, push of up to 8 halfwords into the instruction buffer; full branch prediction, which corrects F1 | `lv_icache`, `lv_bpu`, `lv_ibuf` |
| D | two instructions out of the buffer (through a 2-entry FIFO), RVC expansion, decode | `lv_rvc`, `lv_decode` |
| RN | rename, checkpoint, redirect for direct jumps that the BTB missed | `lv_rename` |
| DS | allocation of ROB, load/store queue and issue queue entries, initial readiness | `lv_core` |
| IS | wakeup and oldest-first selection, one instruction per queue; a second load from the memory queue | `lv_iq` |
| RR | register read and bypass | `lv_rf`, `lv_core` |
| EX | ALU, branch resolution; first stage of multiply and FP | `lv_exu`, `lv_fpu` |
| M1-M4 | address; DTLB, SRAM and way prediction from the lowest tag bits; full tag comparison, forwarding, alignment; write-back and queue update | `lv_lsu`, `lv_dcache` |

## Structures

| Structure | Size |
|-----------|------|
| Reorder buffer | 64 |
| Physical registers | 96 integer, 64 floating point |
| Rename checkpoints | 16 (one per conditional branch or JALR) |
| Issue queues | 2 integer, 1 memory, 1 FP; 12 entries each |
| Load queue, store queue | 32, 16 |
| Load ports | 2; stores, atomics, page walks and replays use port 0 |
| Write buffer (after commit) | 8 x 16 bytes, coalescing |
| Instruction buffer | 32 halfwords, 8 fetch blocks |
| BTB | 512 sets x 2 ways |
| Next-block table | 64 entries, flip-flops |
| Direction predictor | TAGE: 8192 2-bit counters, plus 4 tagged tables of 512 entries with 8, 18, 36 and 64 bits of history |
| Return stack | 16 |
| I-cache | 32 KiB, 8 ways, 64-byte lines, next-line prefetch |
| D-cache | 16 KiB, 4 ways, 64-byte lines, write-back, 4 outstanding misses, 4-stream prefetcher; tags and data stored twice, once for each load port |
| TLBs | 16 (I) and 32 (D) entries for 4K/2M/1G pages; 512-entry shared second level |

Latencies in cycles: ALU 1, load to use 3, multiply and `cpop` 3, FMA 4 (single) and 5 (double),
FP conversion 3, FP move/compare 2. Integer divide, FP divide and square root are iterative.

## How the main mechanisms work

**Speculative wakeup.** ALU results wake their consumers in the cycle of selection.
Loads wake theirs in M1, two cycles before the hit is known. Every source carries a small
vector (`ldv`) of the unconfirmed loads it depends on, with separate bits for each load
port. When a load misses, the `cancel` bit of its port re-arms exactly its consumers; they
stay in the queue until their vector is empty.

**Two load ports.** Port 0 of the memory queue issues the oldest instruction of any kind.
Port 1 issues the youngest load that is ready. Both choices are made in parallel, and in loops
that follow pointers the youngest load is the one the next iteration waits for. Each port has
its own address adder, TLB lookup, store queue search, copy of the cache arrays, alignment and
register write port. Port 1 handles only the common case: a load with an exception, or one that
misses in the same cycle as a load on port 0 but in another line, is replayed on port 0.

**Memories have a whole cycle.** Every SRAM output goes directly into a register, so nothing else
is in the path of a memory access: the address is chosen in one stage, the access fills the next, and
the stage after that works with registers. The macros keep their data for one cycle only. A stage that
cannot take them therefore has the address issued again:

| Memory | Address | Access | Data in a register |
|--------|---------|--------|--------------------|
| I-cache, BTB, direction tables | F0 | F1 | F2 |
| D-cache | M1 | M2 | M3 |
| D-cache for evictions | slot of the array pipeline | next cycle | capture one cycle later |
| second-level TLB | first state of the page walker | `S_L2W` | next state |

Two things keep the earlier speed although the data come a cycle later:

* *Fetch:* the predictor memories answer in F2, too late to choose the next PC without a bubble. The
  next-block table (`lv_bpu.sv`) remembers for recently taken branches the block that came next. It
  is made of flip-flops and answers in F1. F2 compares its choice with the full prediction and corrects it
  at the price of one bubble. The penalty of a mispredicted branch has not changed. While F1 cannot
  advance, its address is read again in every cycle, so the data are there when it can.
* *Loads:* the lowest 8 bits of the D-cache tags (`ptg`) are flip-flops and are compared at the end of M2, so
  that M3 starts with a one-hot way select. The rest of the tag comes from the SRAM and is compared in M3, in
  parallel with the alignment; the result only decides between hit and miss. The way choice must be unique:
  a new line replaces the way of its set that has the same low tag bits, if there is one. Load to use
  stays at 3 cycles.

**Recovery.** A mispredicted branch restores the rename checkpoint and removes all younger
instructions by ROB age in one cycle. Traps, interrupts, xRET, serialising instructions
and memory-order replays wait until they are the oldest instruction and flush everything.

**Branch prediction.** Every taken branch or jump shifts two bits and a hash of its address
and target into the global history. The four tagged tables are indexed with increasingly long
parts of it. The matching entry with the longest history predicts; without a match the plain
counter does. A new entry is ignored while it is still weak, unless a 4-bit counter says that new
entries have been right more often than the alternative.

* The rows of the tagged tables are chosen in F0 with the history at the entry of the block before. The
  newest branch is therefore missing from the row, but the tag comparison in F2 includes it.
* Training happens when a branch resolves and uses the values read at the prediction, which
  travel with the branch. Table writes wait in two-entry buffers for a free cycle; each buffer
  writes at most every second cycle.
* The BTB has its valid bit in the memory. The core clears it after reset through the write buffer,
  which takes about 1000 cycles; until then nothing is predicted.
* A wrong prediction allocates an entry in a table with longer history.

`sim/bpmodel.cpp` is a fast model of the predictor for comparing sizes and history lengths.
It reads branch traces recorded with the simulator option `--btrace`:

```bash
c++ -O3 -std=c++17 sim/bpmodel.cpp -o build/bpmodel
build/obj/Vtb_top --mem 16 --btrace build/cm.bt build/coremark/coremark_o3_10.elf
build/bpmodel build/cm.bt tage=1 nthist=0 slot3=1 skipweak=1 ufail=4 rinit=1 l0=8 l1=18 l2=36 l3=64
```

These settings describe the predictor in the RTL. The model leaves out wrong-path fetches and the
exact timing of updates, and counts fewer mispredictions than the RTL (CoreMark: 2.7 instead of 3.3
per 1000 instructions). Use it to compare designs, not for absolute numbers.

**Memory ordering.** Loads run ahead of older stores. A store that finds a younger load
which has already read stale data marks it for replay, and a small predictor makes that
load wait next time. Stores leave the store queue after commit into the write buffer.
Loads see the store queue and the write buffer.

* The check compares the ages of two stores by the sign of the distance of their tags. The
  store that a load took its data from may have left the queue before the check.
* A load that matches a store by its page offset but not by its page waits until that store has
  left the queue. After 15 replays in a row the memory queue gets a slot, because an instruction
  that the replayed loads wait for may still be in it.

**Cache scheduling.** The data arrays are single-ported and the array pipeline never
stalls. Slots in which neither port loads carry fills, evictions, write-buffer writes and
prefetch probes. Writes go to both copies of the arrays; the other operations read copy 0. When such work becomes urgent it takes the slot and the load waits in the queue.

**Address translation.** Page tables are walked by hardware through the data cache.
A and D bits are not set by hardware (Svade): a clear bit raises a page fault. A first-level
TLB only hits if the permission check passes too, so every fault is confirmed by a new walk.

**FP result bus.** See [interfaces.md](interfaces.md#floating-point-unit). The result cycle
is reserved at issue, so units with different latencies share one port without arbitration.

## Rules that keep the clock fast

These are easy to break when changing the RTL:

* `kill` never gates a wakeup. The consumers of a killed instruction are younger and die too.
* Free counts of ROB, queues and issue queues are registered. An entry freed in this cycle
  can be used one cycle later. Late strobes only select between prepared comparisons.
* Dispatch compares its source tags with all integer queue entries while the selection
  runs, then combines the result with the grants. The assertion `a_early` in `lv_core.sv`
  checks that this equals a comparison with the wakeup nets.
* The FP queue hears of integer results one cycle late, which keeps it out of that path.
* Load results enter the bypass network without a check for kills; only the write-back is gated.
* The slot arbiter of the load/store unit first decides who is next. The late signal
  `arr_urg_n` only decides whether it may go.
* The commit port of rename and its flush are registered together. Checkpoints are written one
  cycle after the branch was renamed.
* The ALU gets its control signals decoded and registered (`alu_dec` in `lv_pkg.sv`). Its result goes
  through one AND-OR (`lv_late`) into the operand registers; everything else in the bypass is combined before.
* A load result is offered to the bypass network whether the load hit or not. After a miss `cancel` stops
  the readers, so the hit signal only gates the write-back.
* Checks for "a + b equals c" use no adder (`sum_is` in `lv_core.sv`), for example for the target of a
  predicted branch.
* At most one wakeup per cycle has a given tag (`a_wk1`), so matches are ORed, never prioritised.
* The tails of the load and store queue follow a kill one cycle late. Nothing is dispatched that early (`a_lk`).
* The choice of the integer queue uses the occupancy of the cycle before.
* The leading-zero count of the FMA ends at a marker bit where the exponent does, so no comparison
  comes before the normalisation shift.
* The next fetch address is the latest signal of the front end and goes to all its memories. It is
  chosen once, one-hot, from candidates that are complete, including the hash for the tagged tables.
* SRAM outputs feed registers and nothing else, and their inputs come from the first gates of a stage.
* Physical addresses are compared at the end of the stage that translates them (F1, M2), with the
  low D-cache tag bits, the miss registers and the write buffer. The next stage starts with registers that select
  data. An entry that changes in the same cycle is compared with its new address. The assertions
  `a_fm`, `a_ms` and `a_wm` check every early comparison against the direct one, and `a_dc_dup` in
  `sim/tb_top.sv` that never more than one way matches.
* Store data take three cycles from the register file to the store queue, so this read port never
  limits the clock.
* The write address and the write response of the bus are registered in `lv_biu.sv`.
* Floating-point flags and the dirty state reach the CSRs one cycle after commit; reads see the
  pending values.
* Every wide leading-zero count, multiplier and adder tree uses `lv_prim.sv`.
* A register file is made of tiles of 16 registers by 16 bits, each with its own drivers for the select
  and data lines, so that no wire serves cells that stand far apart. Reads and writes are one-hot
  AND-OR structures. At most one port may write a register in a cycle (assertions `a_w1`). The layout
  places the flip-flops as an array (`syn/pnr/array.tcl`); without that, the wires do not fit.
  Simulation uses a plain array instead, because the gates of the tiles make it several times slower.
  A build with `DEFS=+define+LV_RF_TILES` simulates the tiles and compares every read with that array.
* The latency of a floating-point operation is decoded before it enters the queue, one-hot
  (`fpp_t.lat`): it selects the slot in the result pipeline directly.
* The D-cache keeps the set of a missed line in a register (`pset`) from the moment the request starts.
* The instruction buffer pops without arithmetic. The four halfwords in view are marked by one-hot registers that only
  rotate, and each halfword stores its valid bit, whether an instruction that starts there has 16 bits, and where the
  prediction ends. The number of entries learns of a pop one cycle later, for the push side only.
* Writes of the predictor tables wait while the same row could be read. Their row is compared with every candidate for
  the next fetch address, and the choice between the candidates selects the result.
* Do not take bits directly from an element of an array of vectors if these do not start at bit 0
  (`mline[i][11:6]` with `logic [39:6] mline [4]`). Read the element into a wire first. Yosys 0.52 and
  0.62 connect wrong bits here, mostly without a warning. `syn/flow.py` refuses such code.

**Longest paths** of `lv_top` in the synthesis without wires, 1.565 ns in all:

| Period needed | Path |
|---------------|------|
| 1.57 ns | last stage of the double-precision fused multiply-add: rounding, then forwarding to the operands of the next operation |
| 1.56 ns | integer to floating point, first stage: absolute value, leading zeros, shift |
| 1.53 to 1.55 ns | data of the BTB, the I-cache and the TLB into their registers. The memories start to read at the falling clock edge, 0.6 ns after the rising one (see [layout.md](layout.md)) |
| 1.52 ns | first and third stage of the multiply-add units |
| 1.50 to 1.52 ns | choice in the instruction queues, free list of the renaming, division |

About 2000 of the 82000 registers need more than 1.5 ns, spread over all units. A shorter period would need changes nearly
everywhere, and faster memories first.

## Limits

* Two instructions per cycle are renamed and committed. The list search loops of CoreMark reach
  that limit (six instructions in 3 cycles), so more load ports would not help them.
* One store starts per cycle, always on port 0.
* Copies larger than the cache are limited by the four outstanding misses.
* No PMP and no debug triggers. OpenSBI accepts this; M-mode protection is not available.
* Misaligned loads and stores trap and are emulated by firmware or the kernel.
* No second-level cache and no coherence with other bus masters: single core only,
  and DMA needs software cache maintenance, for which there are no instructions (no Zicbom).
* A load that needs the data of the store directly before it takes about 10 cycles.
