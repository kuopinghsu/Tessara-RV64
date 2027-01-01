# Architecture of the Tessara-RV64 core

RV64GC with the extensions of the [profile RVB23](#profile-rvb23); M, S and U mode; Sv39 with 16-bit ASIDs. All sizes are parameters in `rtl/lv_pkg.sv`. The issue width is one of them: `ISSUE=1`, `2` or `4`
instructions per cycle are renamed, dispatched and committed. The default is 4. Sizes are given for all three where they differ; what else
differs is in [Issue width](#issue-width), and [benchmarks.md](benchmarks.md) has the measurements. With 4, up to eight instructions are
issued per cycle (four integer, two loads, one store address, one FP), with 2 up to five and with 1 up to three.

## Pipeline

```
F0 | F1 | F2 | (IB) | D | RN | DS | IS | RR | EX / M1 | M2 | M3 | M4
```

| Stage | Work | Files |
|-------|------|-------|
| F0 | next PC; addresses of BTB, direction tables and I-cache | `lv_frontend`, `lv_bpu` |
| F1 | access to these memories; ITLB; the next-block table chooses the next PC (a taken branch that it knows costs no bubble) | `lv_bpu`, `lv_tlb` |
| F2 | with the registered memory outputs: tag comparison, way select, push of up to 8 halfwords, 16 with 4 issues, into the instruction buffer; full branch prediction, which corrects F1 | `lv_icache`, `lv_bpu`, `lv_ibuf` |
| D | a group of up to 1, 2 or 4 instructions out of the buffer (through a FIFO for two groups), RVC expansion, decode | `lv_rvc`, `lv_decode` |
| RN | rename, checkpoint, redirect for direct jumps that the BTB missed | `lv_rename` |
| DS | allocation of ROB, load/store queue and issue queue entries, initial readiness | `lv_core` |
| IS | wakeup and oldest-first selection, one instruction per queue; from the memory queue also a second load and, with 4 issues, a store | `lv_iq` |
| RR | register read and bypass | `lv_rf`, `lv_core` |
| EX | ALU, branch resolution; first stage of multiply and FP | `lv_exu`, `lv_fpu` |
| M1-M4 | address; DTLB, SRAM and way prediction from the lowest tag bits; full tag comparison, forwarding, alignment; write-back and queue update | `lv_lsu`, `lv_dcache` |

With `ISSUE=4`, dispatch and retirement each handle up to four instructions per cycle. In the default out-of-order core, the
issue queues can send up to eight operations to register read in one cycle: four integer operations, two loads, one store address,
and one floating-point operation. These operations can come from different dispatch cycles. In Kanata, count starts of `RR:*` to
measure issue throughput. `IS` includes time spent waiting in the issue queue and can resume after a speculative issue is cancelled.

## Structures

Three numbers with slashes are those of the cores with 1, 2 and 4 issues.

| Structure | Size |
|-----------|------|
| Reorder buffer | 32 / 64 / 128 (`ROB=`) |
| Physical registers | 64 / 96 / 128 integer, 64 floating point |
| Rename checkpoints | 8 / 16 / 32 (one per conditional branch or JALR) |
| Issue queues | 1 / 2 / 4 integer with 12 entries each, 1 memory with 8 / 12 / 24, 1 FP with 8 / 12 / 12 |
| Load queue, store queue | 16 / 32 / 32, 16 (`SQ=`) |
| Load ports | 1 / 2 / 2; atomics, page walks and replays use port 0 |
| Port for store addresses | with 4 issues (`LV_NSP`); without it stores use port 0 of the loads |
| Store buffer (after commit, "write buffer" in the RTL) | 8 x 16 bytes, coalescing (`SB=`) |
| Instruction buffer | 32 / 32 / 64 halfwords, 8 fetches |
| BTB | 1024 / 1024 / 2048 entries, 2 ways, with 4 issues in two banks (`BTB=`) |
| Next-block table | 64 entries, flip-flops |
| Direction predictor | TAGE: 8192 2-bit counters, plus 4 / 4 / 6 tagged tables of 512 entries with up to 64 / 64 / 128 bits of history (`LV_TG_N`, `LV_GHR_W`); with 4 issues two banks of all of them |
| Return stack | 16 |
| I-cache | 32 KiB, 8 ways, 64-byte lines, 2 fill buffers (`LV_IC_FB_N`), next-line prefetch |
| D-cache | 16 / 16 / 32 KiB, 4 / 4 / 8 ways (`DC=`), 64-byte lines, write-back, 8 miss registers (`LV_MSHR_N`), 4 evict buffers (`LV_EV_N`), 4-stream prefetcher; a copy of tags and data for each load port |
| TLBs | 16 (I) and 32 (D) entries for 4K/2M/1G pages; 512-entry shared second level |
| Physical memory protection | 16 entries, regions from 4 KiB on; one checker for fetch and one for each port of the memory pipeline |

Latencies in cycles: ALU 1, load to use 3, multiply and `cpop` 3, FMA 4 (single) and 5 (double),
FP conversion 3, FP move/compare 2. Integer divide, FP divide and square root are iterative.

## Issue width

One source makes all widths. `lv_pkg` derives the other sizes from `LV_ISSUE`; each can be set on its own as well.

| | `ISSUE=1` | `ISSUE=2` | `ISSUE=4` |
|---|---|---|---|
| Fetch | 16 bytes | 16 bytes | 32 bytes: two blocks of 16 bytes from one cache line |
| Integer queues, each with an ALU | 1 | 2 | 4 |
| Branches resolved per cycle | 1 | 1 | 2, in queues 0 and 1 |
| Multiplier and divider | queue 0 | queue 1 | queue 2 |
| Load ports | 1 | 2 | 2 |
| Store addresses | on the load port | on load port 0 | on a port of their own |
| Instructions issued per cycle, at most | 3 | 5 | 8 |
| Rename checkpoints, new ones per cycle | 8, 1 | 16, 1 | 32, 2 |
| Reorder buffer | 32 | 64 | 128 |
| Integer registers | 64 | 96 | 128 |
| Load queue | 16 | 32 | 32 |
| Memory and FP issue queue | 8, 8 | 12, 12 | 24, 12 |

* **Fetch with `ISSUE=4`.** The I-cache data, the BTB and the direction tables have two banks, chosen by bit 4 of the address,
  so that any two neighbouring blocks can be read together. A fetch ends at the end of the cache line. The first taken
  branch of the two blocks ends it as well.
* **Choice of the integer queue.** Every instruction of a group gets another queue if possible. With 4 queues the choice
  is made during rename, from the number of waiting instructions one cycle earlier; branches go to queue 0 or 1.
* **Two branches in one cycle.** If both were predicted wrong, the older one redirects the fetch. Checkpoints are given free
  one per cycle, because each of them trains the direction tables; a group can still take two.
* **Groups.** The slots of a group leave the dispatch stage in order. If one finds its queue full, those behind it wait too.

## Profile RVB23

The core has every mandatory extension of the RISC-V profiles RVB23U64 (what programs can use) and RVB23S64 (what a kernel can use). One of them, Zicclsm, needs
firmware. The tables follow the text of the profile, one row for each extension. They say what the RTL does, in which files of `rtl/`, and which programs check it.
This is the result of the project's own tests, no certification.

Names that end in `.S` are programs in `sw/tests` (`make directed`). "ISA" stands for the riscv-tests (`make isa`), "ACT" for the RISC-V architecture tests (`make archtest`),
"random" for the random programs (`make stress`), "decode" for the comparison of the decoder with Spike (`make decode`). The [README](../README.md#verification) has the results.

**RVB23U64, mandatory**

| Extension | In this core | Files | Checked by |
|---|---|---|---|
| RV64I | complete, little-endian | `lv_decode`, `lv_exu`, `lv_lsu` | ISA, ACT, random, decode |
| M | multiplications take 3 cycles, the time of a division depends on the operands | `lv_exu` | ISA, ACT, random |
| A | Zalrsc and Zaamo | `lv_lsu` | ISA, ACT, random, `lrsc.S` |
| F, D | all rounding modes and flags | `lv_fpu`, `lv_fp_*` | ISA, ACT, random, `make fpu` against SoftFloat |
| C | complete, with the loads and stores of D | `lv_rvc` | ISA, ACT, random; decode takes all encodings of 16 bits |
| B | Zba, Zbb, Zbs | `lv_exu` | ISA, ACT, random |
| Zicsr | an address without a register raises an illegal instruction exception | `lv_csr` | ACT, `make csr`: all 4096 addresses in M, S and U mode |
| Zicntr | `cycle`, `time`, `instret` | `lv_csr` | ACT, `instret.S`, `smode.S` |
| Zihpm | [eight counters for events](performance-counters.md), the other 21 read zero | `lv_csr` | ACT, `hpm.S`, `pmu.S` |
| Ziccif | an aligned instruction of 32 bits is fetched in one piece, also while a store changes it | `lv_icache` | `patch.S` |
| Ziccrse | `lr` and `sc` work in all of the cached memory, and a loop of them ends, whatever the interrupts in between do | `lv_lsu` | `lrsc.S` |
| Ziccamoa | all of Zaamo works in the cached memory. Memory that is not cached and devices give an access fault | `lv_lsu` | ISA, ACT, `svpbmt.S` |
| Zicclsm | **needs firmware:** a misaligned load or store traps, and M mode has to emulate it, as OpenSBI does, but not for `flh` and `fsh`: see [Limits](#limits) | `lv_lsu` | the trap: ISA, ACT; with OpenSBI: `make linux-test` |
| Za64rs | a reservation covers 8 aligned bytes. An `sc` ends it, and so does a cache-block operation. It also ends when its line leaves the cache | `lv_lsu` | `lrsc.S` |
| Zic64b | blocks of 64 bytes, the lines of both caches | `lv_pkg` | `cbo.S`, `cboz.S` |
| Zicbom | complete | `lv_lsu`, `lv_dcache` | ACT, `cbo.S`, `cbo_err.S`, `cbo_evict.S`, random with a DMA device |
| Zicboz | complete | `lv_lsu`, `lv_dcache` | ACT, `cboz.S`, random |
| Zicbop | the prefetches have no effect. They never trap, whatever the address is | `lv_decode` | ACT, `hints.S` |
| Zihintntl | the hints have no effect | `lv_decode` | ACT, `hints.S` |
| Zihintpause | `pause` works like a `fence`: a loop that waits for a change in memory takes 12 to 15 cycles for each pass with it, and 1 to 4 without | `lv_decode` | ACT, `hints.S` |
| Zawrs | `wrs.nto` and `wrs.sto` end at once, as if the wait had been cut short | `lv_decode` | `svinval.S`, random |
| Zkt | the instructions of its list take the same time for all values | `lv_exu` | `zkt.S` measures it |
| Zicond | complete | `lv_exu` | ACT, random |
| Zimop, Zcmop | a `mop.r.n` or `mop.rr.n` writes zero, a `c.mop.n` does nothing | `lv_decode`, `lv_rvc` | ACT, random, decode |
| Zcb | complete | `lv_rvc` | ACT, random, decode |
| Zfa | complete, for F and D | `lv_fp_misc` | ACT, random, `make fpu` |

**RVB23S64, mandatory** in addition

| Extension | In this core | Files | Checked by |
|---|---|---|---|
| Zifencei | `fence.i` waits for all stores before it and empties the I-cache | `lv_core`, `lv_icache` | ISA, ACT, `patch.S` |
| Ss1p13 | the registers, traps and interrupts of S mode in version 1.13 | `lv_csr`, `lv_rob` | ISA, ACT, `smode.S`, `strap.S`, `make csr` |
| Svbare, Sv39 | the modes 0 and 8 of `satp`; a write with another mode has no effect. ASIDs have 16 bits | `lv_mmu`, `lv_tlb`, `lv_csr` | ISA, ACT, `asid.S`, `ptebits.S`, `superpage.S`, random |
| Svade | an access to a page with A = 0, or a write with D = 0, is a page fault. The core never writes a page table | `lv_mmu` | ACT, `ptebits.S`, random |
| Ssccptr | page tables can be anywhere in the main memory, also in the D-cache. Outside of it the walk ends with an access fault | `lv_mmu` | every program with Sv39, `ptebits.S` |
| Sstvecd | direct and vectored; the base can be any multiple of 4 | `lv_csr` | `smode.S`, `strap.S` |
| Sstvala | the address that failed, or the instruction if it is illegal | `lv_rob`, `lv_csr` | `strap.S`; lockstep compares it at every trap |
| Sscounterenw | all 32 bits of `scounteren` can be written | `lv_csr` | `smode.S`, `hpm.S` |
| Svpbmt | pages of the types NC and IO go past the cache | `lv_mmu`, `lv_lsu` | ACT, `svpbmt.S`, `ptebits.S`, random |
| Svinval | `sfence.inval.ir` empties the TLBs, the other two do nothing | `lv_decode` | `svinval.S`, random |
| Svnapot | pages of 64 KiB, the only size of the specification | `lv_mmu`, `lv_tlb` | ACT, `svnapot.S`, `ptebits.S`, random |
| Sstc | the timer interrupt is pending exactly as long as `time` has reached `stimecmp` | `lv_csr` | `sstc.S`, Linux |
| Sscofpmf | overflow interrupts, filters by mode and `scountovf`. Beyond the profile: Smcntrpmf | `lv_csr` | `hpm.S`, Linux |
| Ssu64xl | `sstatus.UXL` is always 2 | `lv_csr` | `smode.S` |

**What firmware has to do.** OpenSBI does all of this, except for two instructions in the first point. It learns from the device tree and from its own checks which extensions there are.

* emulate misaligned loads and stores (Zicclsm). Each of them costs a trap into M mode, so programs should avoid them. OpenSBI cannot do it for `flh` and `fsh`,
  and that is dangerous: see [Limits](#limits)
* permit what is off after reset: Sstc and Svpbmt (`STCE` and `PBMTE` in `menvcfg`), Zicbom and Zicboz (`CBIE`, `CBCFE`, `CBZE`), the counters (`mcounteren`), and the
  traps and interrupts for S mode (`medeleg`, `mideleg`)
* choose the events of the counters: their registers belong to M mode, so a kernel asks for them through the SBI

**Options that the core has**

| Option | RVA23 | In this core | Files | Checked by |
|---|---|---|---|---|
| Zfhmin | yes | loads, stores, moves and conversions of half-precision numbers, see "Half precision" below | `lv_decode`, `lv_fp_misc`, `lv_lsu` | ACT, `zfhmin.S`, random, decode, `make fpu` |
| Ssnpm, Sspm, Supm | Ssnpm, Supm | pointer masking with 0, 7 or 16 bits, see "Pointer masking" below. Beyond the profile: Smnpm, Smmpm | `lv_lsu`, `lv_csr` | `ptrmask.S`, random, `make csr` |
| Ssstrict | no | every encoding and every CSR address without a function raises an illegal instruction exception, in every mode. The core has no instructions and no registers of its own | `lv_decode`, `lv_rvc`, `lv_csr` | decode, `make csr` |

**Options that the core does not have.** The costs are estimates from reading the RTL, nothing of it has been built or measured. The second column says whether
the profile RVA23 demands the option.

| Option | RVA23 | Cost in the RTL | Worth adding? |
|---|---|---|---|
| Svvptc | no | small: a page fault that was found on a wrong path has to be forgotten when the path ends, in `lv_lsu` and `lv_frontend` | yes: Linux 6.12 then leaves out the fence behind each page that it maps for a program, and here every fence empties all TLBs. See below |
| Zbc | no | small: one more unit beside the multiplier | yes: CRC-32 in Linux, checksums and GCM in libraries |
| Zkn, Zks | no | small to medium: AES, SHA-2, SM3, SM4 and permutations | yes for encryption, as long as there are no vectors |
| Zkr | no | small, but it needs a physical source of noise | only in a chip that has one |
| Zabha | no | small: smaller sizes in the unit for atomics | later: a future profile is meant to demand it. With a single core it saves only a few instructions |
| Zacas, Ziccamoc | no | large: a third operand, and pairs of registers for 128 bits | as Zabha |
| Zama16b | no | large: misaligned accesses in hardware, on the path with the least time left | as Zabha |
| Zfh | no | medium: a third format in every unit | no: Zfhmin is enough for most programs |
| Zfbfmin | no | small: conversions, beside those of Zfhmin | no: little software uses it without vectors |
| V, Zvfhmin, Zvbb, Zvkt | yes | very large: registers, units and memory paths of their own | only for RVA23 |
| Zvfh, Zvfbfmin, Zvfbfwma, Zvbc, Zvkng, Zvksg, Zvkg, Zvknc, Zvksc | no | need V first | only with V |
| Zicfilp | no | small to medium: a state behind every indirect jump | when distributions are built with it. The instructions of such programs are hints here |
| Zicfiss | no | medium: a stack pointer of its own, and a page type for which only its instructions may store | as Zicfilp: here the instructions at the beginning and the end of a function are those of Zimop and Zcmop, without an effect |
| Sv48, Sv57 | no | medium: longer addresses in the program counter, the branch predictor and the TLBs | no: Sv39 has 256 GiB for each program. Linux finds out by itself which modes there are |
| Svadu | no | medium: the page walk has to write | no: it only saves page faults, and Linux sets the bits itself |
| Sdtrig | no | medium: comparisons for fetches, loads and stores | for debugging. The registers are there and say that there is no trigger |
| Sha | yes | very large: a second stage of translation and a second set of registers | only for RVA23 or virtual machines |

So five extensions that RVA23 demands are missing: V, Zvfhmin, Zvbb, Zvkt and Sha, which stands for several.

**Svvptc** would promise that an access finds an entry of a page table that has become valid, without a fence and in a bounded time. The TLBs would allow it: they keep valid
translations only, and a page walk sees every store that has been committed. But a load or store on a mispredicted path may find the empty entry, and its page fault stays in a register until the
next trap, CSR write or `sfence.vma`. An access long after the entry has become valid can then still get this fault. `sw/tests/asid.S` checks that this happens at most once for an entry. The
specification allows it without Svvptc, and a kernel that finds nothing wrong repeats the access. So the device tree must not list Svvptc.

## How the main mechanisms work

**Speculative wakeup.** ALU results wake their consumers in the cycle of selection.
Loads wake theirs in M1, two cycles before the hit is known. Every source carries a small
vector (`ldv`) of the unconfirmed loads it depends on, with separate bits for each load
port. When a load misses, the `cancel` bit of its port re-arms exactly its consumers; they
stay in the queue until their vector is empty.

**Two load ports.** Port 0 of the memory queue issues the oldest instruction of any kind, or the oldest load if stores have their own port.
Port 1 issues the youngest load that is ready. Both choices are made in parallel, and in loops
that follow pointers the youngest load is the one the next iteration waits for. Each port has
its own address adder, TLB lookup, store queue search, copy of the cache arrays, alignment and
register write port. Port 1 handles only the common case: a load with an exception, or one that
misses in the same cycle as a load on port 0 but in another line, is replayed on port 0.

**A port for store addresses.** With 4 issues (`LV_NSP=1`) the memory queue has a third port, which issues the oldest store that is
ready, beside two loads. Atomics and cache operations start there as well. The port has an address adder, a TLB lookup, a PMP checker and
the comparison with the load queue that finds younger loads with old data. It never reads the cache and has no result. The data of a
store are read from the registers separately, one store per cycle, so more than one such port would not help. A store that missed the TLB comes back
on this port, while without it that takes a slot from the loads. Only one exception is reported per cycle: if a store and a load on port 0 have
one at the same time, the store reports it and the load is replayed.

Beside this port a store can join an entry of the store buffer even while the entry is being written into the D-cache. With the port loads start
earlier and leave the D-cache free more often, so entries are written sooner, and stores meet them in this state more often. The write has taken its
bytes already, so the entry keeps those of the new store and is written once more. Without the port such a store waits until the entry is free, two cycles
at most.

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
* *Loads:* the lowest 8 bits of the D-cache tags (`ptg`; 10 bits with 8 ways, 12 with 16) are flip-flops and are compared at the end of M2, so
  that M3 starts with a one-hot way select. The rest of the tag comes from the SRAM and is compared in M3, in
  parallel with the alignment; the result only decides between hit and miss. The way choice must be unique:
  a new line replaces the way of its set that has the same low tag bits, if there is one. Load to use
  stays at 3 cycles.

**Recovery.** A mispredicted branch restores the rename checkpoint and removes all younger
instructions by ROB age in one cycle. Traps, interrupts, xRET, serialising instructions
and memory-order replays wait until they are the oldest instruction and flush everything.

**Branch prediction.** Every taken branch or jump shifts two bits and a hash of its address
and target into the global history. The tagged tables are indexed with increasingly long parts of it: 8, 18, 36
and 64 bits with 1 and 2 issues, 8, 14, 26, 46, 80 and 128 bits with 4 issues. The matching entry with the longest
history predicts; without a match the plain counter does. A new entry is ignored while it is still weak, unless a
4-bit counter says that new entries have been right more often than the alternative.

* The rows of the tagged tables are chosen in F0 with the history at the entry of the fetch before. The
  newest branch is therefore missing from the row, but the tag comparison in F2 includes it. The record of a branch has
  the full history and seven bits that lead back to the one before (`hback_t`), from which the training makes the row again.
* A branch trains the direction tables when its rename checkpoint is given free (`LV_TRN_ORD`). It and all older branches are
  resolved then: the tables learn in program order, and not from the instructions behind a mispredicted branch. Two cases are left out, because
  the reorder buffer has not been asked: branches that were executed behind an instruction that traps are learned, too, and those that still
  wait for their turn when a trap empties the pipeline are lost. The values read at the prediction are kept beside the checkpoint, not in
  the reorder buffer. Table writes wait in two-entry buffers for a free cycle; each buffer writes at most every second cycle.
* In a short loop many branches are in flight that have all read the same counter before the first of them trains it. If each went on from
  what it had read, all of them together would count as one, and a counter that has just turned would turn back. So the last two writes of
  the tagged tables and of the plain counters are remembered, and a branch goes on from there if its counter is among them
  (`LV_TRN_LAST`). Without this, CoreMark `-O2` has 3.8 instead of 2.1 mispredictions
  per 1000 instructions with 2 issues.
* One branch trains in a cycle, so one checkpoint is given free in a cycle. With 4 issues that is not enough for a loop with two branches in
  four instructions, which takes two checkpoints in every cycle. When only a quarter of the checkpoints is left, a second one is given
  free if its branch was predicted right, and this branch trains nothing.
* A wrong prediction gives the branch an entry in the first table with a longer history that has room, and a second one at least
  two tables further on. So a branch that needs a long history gets there soon.
* An entry that was right where the next shorter history was wrong is useful, and nobody takes its place. This mark has the number of
  a period, 1 to 3. A counter goes up by one for each useful entry that a search for room meets before a free one, and down
  by two for each search that finds one. A search that finds no room counts four times (`LV_TG_AGE`), because its branch goes on to be
  predicted wrong. At 256 the next period starts, and the marks of the one before count no longer (an entry that nobody has replaced after three
  periods counts again, because the numbers repeat). Marks without an end
  would fill the tables with what earlier parts of a program have left behind.
* The stack of return addresses is that of the fetch. After a mispredicted branch the position and the top entry are set back. After a trap, a
  write to a CSR and everything else that empties the pipeline that is not enough: the calls that were fetched behind this instruction have
  written over the addresses, and a function that ends with a write to a CSR, as many do in a kernel, was predicted wrong at its return each
  time. So the reorder buffer has a second stack with the calls that have retired, and the whole stack is taken from there (`LV_RAS_COPY`).
* After a trap, a return from it, a write to a CSR and everything else that empties the pipeline the history goes on with the branches that
  were fetched behind this instruction and never executed. They are mostly the same ones each time, so the tables find again what they have
  learned. To begin with an empty history brought nothing: +0.3 % instructions per cycle in a program of FreeRTOS, -0.6 % in one of Zephyr.
* The BTB has two entries for a block of 16 bytes, but the direction tables know every branch. The rename stage follows a conditional branch
  that they call taken and that the BTB does not have, as it does with a direct jump (`LV_BR_LATE`). That costs about half as much as a
  mispredicted branch, and the BTB gets the branch at the same time.
  The BTB is written in a cycle in which the fetch reads another row. A loop that fits into one fetch leaves no such cycle, so after 16
  cycles the write gets one without a fetch. Otherwise a second branch in the loop could stay without an entry until the loop ends.
* The BTB has its valid bit in the memory. The core clears it after reset through the write buffer,
  which takes two cycles for every row, about 1000 with the default size; until then a branch is followed from the decode stage on
  at the earliest.
* A branch can stand in both ways of its row: when an entry of another program ends inside an instruction, the block is fetched again
  without a prediction, and the branch behind it is learned as a new one. The prediction comes from way 0 then, and so a new target goes there.
* A new branch that finds no entry of its own goes into the way that was not written last, if the last write was to the same
  row, and otherwise into a pseudo-random way; a quarter of the choices in the same row are random, too. A bit that only
  toggles is not enough. In a block with three branches, even if one of them is only reached on the wrong path, the same
  writes came back in every round of a loop and always threw out the branches that were needed: Dhrystone lost 6 % with 1 issue and
  25 % with 4 issues that way, the latter with some memory timings only.

`sim/bpmodel.cpp` is a fast model of the predictor for comparing sizes and history lengths.
It reads branch traces recorded with the simulator option `--btrace`:

```bash
c++ -O3 -std=c++17 sim/bpmodel.cpp -o build/bpmodel
build/obj/Vtb_top --mem 16 --btrace build/cm.bt build/coremark/coremark_o2_10.elf
build/bpmodel build/cm.bt                            # the predictor of the RTL with 4 issues; w=1 or w=2: with 1 or 2
build/bpmodel build/cm.bt nt=4 ghr=64 age=0 late=0   # 4 tables, 64 bits of history, LV_TG_AGE=0, LV_BR_LATE=0
build/bpmodel build/cm.bt rinit=1                    # tables with random contents at the start
```

The model has the tables, the BTB and the hashes of the RTL and goes from fetch to fetch. It leaves out fetches on a wrong path and
counts fewer mispredictions than the RTL (CoreMark `-O2`: 1.5 instead of 1.8 per 1000 instructions). Use it to compare designs, not for
absolute numbers.

**Memory ordering.** Loads run ahead of older stores. A store that finds a younger load
which has already read stale data marks it for replay, and a small predictor makes that
load wait next time. Stores leave the store queue after commit into the store buffer.
Loads see both.

* The check compares the ages of two stores by the sign of the distance of their tags. The
  store that a load took its data from may have left the queue before the check.
* A load that matches a store by its page offset but not by its page waits until that store has
  left the queue. After 15 replays in a row the memory queue gets a slot, because an instruction
  that the replayed loads wait for may still be in it.
* A `fence` has an entry in the store queue. Younger loads wait until the older stores have reached memory or the
  device. CSR instructions wait as well, because a fence treats them like accesses to devices: after a store to `mtime` and a `fence`, `time` shows the new value.

**Size of the D-cache.** The caches are read with untranslated address bits, so a way cannot be larger than a page, 4 KiB, and a larger
cache has more ways: 4, 8 or 16 (`LV_DC_WAYS`). What the size is worth is in [benchmarks.md](benchmarks.md#data-cache).

* The replacement follows a binary tree of W - 1 bits for each set with W ways. Every bit points to the half that was not used last. W misses in a row
  replace all lines of a set, the one that was used last at the end.
* Every choice between the ways is one-hot with AND-OR, which grows by one gate for twice the ways. The fill engine reads what it has to know about
  a set into registers before it chooses: valid and dirty bits, low tag bits, the tree, and which lines have to stay. The assertion `a_vic` compares
  its choice with a direct one.
* The valid bits of all ways are read in M2, like the low tag bits. A line that leaves loses its valid bit one cycle after the decision.

**Lines that share a way.** Two lines of a set with the same lowest 8 tag bits, which are a multiple of 1 MiB apart, cannot be in the D-cache together: the
second one takes the way of the first. With pages at random places, as an operating system gives them, two of the lines that belong into a set are such
a pair in one of 43 sets with 4 ways. With 8 bits it would be one of 10 sets with 8 ways and one of 3 with 16, so these compare 10 and 12 bits, and
such lines are 4 and 16 MiB apart. A store that has waited for its line owns it (`wown` in `lv_dcache`) until it is
written, and the fill engine does not replace the line before. Without this rule, stores to several such lines could replace each
other's lines for ever.

**Cache scheduling.** The data arrays are single-ported and the array pipeline never
stalls. Slots in which neither port loads carry fills, evictions, write-buffer writes and
prefetch probes. Writes go to both copies of the arrays; the other operations read copy 0. When such work becomes urgent it takes the slot and the load waits in the queue.
A fill that needs a free evict buffer first is not urgent: loads go on until the memory has taken a line.

**Cache-block operations (Zicbom, Zicboz).** `cbo.clean` writes a dirty line back and keeps it, `cbo.flush` also removes it, and `cbo.inval`
removes it without writing it back. A line has 64 bytes; any address in it will do. The operations are for DMA:

* Before a device reads a buffer: `cbo.clean` for every line, `fence`, then start the device.
* Before a device writes a buffer: `cbo.inval` or `cbo.flush` for every line, so that no dirty line is written over the new data. After
  it has finished: `fence`, then `cbo.inval` for every line again, because the prefetcher may have read the old data meanwhile.

How they work:

* An operation has an entry in the store queue and runs as the oldest instruction, like an `lr` without a result. It waits until the
  store buffer is empty. Loads behind it wait from dispatch on, so they never see the line as it was before.
* The cache first lets every fill and every write-back of this line end: a fill that was requested earlier can bring old data.
  Then it probes the tags in the way of a prefetch, and a dirty line takes the way of an eviction.
* The operation is complete when the line is in an evict buffer. The next `fence` waits for the answer of the bus, so a loop over a
  buffer uses all evict buffers. The next access to a device or to a page that is not cached waits for it, too.
* `menvcfg` and `senvcfg` decide what S and U mode may do. With `CBIE` = 1 an invalidate is carried out as a flush, so that a lower mode
  cannot bring back old data. The decoder knows this, so the cache only sees the operation that has to be done.
* The right to read is enough. A violation is reported as a page fault or access fault of a store, with the address from the register.
  Devices allow the operations, which have no effect there.
* The I-cache is not affected. Code that came by DMA needs `cbo.inval` and then `fence.i`.
* An operation ends the reservation of an earlier `lr`. Behind it a program can see what a device has written, and then the `sc` has to fail.
  For the same reason the reservation ends when its line leaves the cache for another one.
* The prefetch instructions are hints and do nothing.

`cbo.zero` fills a line with zeros and does not read it from memory:

* It needs the right to write and goes through the store queue like a store, so the instructions behind it go on. Only loads and page walks
  wait for it.
* After its commit the cache drops the old line, and in the same cycle a line of zeros appears in a miss register, as if the memory had just
  answered. The fill engine installs it later. So nobody finds the old data in between.
* The tags are probed between two beats of the line before. A loop therefore needs 11 cycles for each line.
* `CBZE` in `menvcfg` and `senvcfg` allows it below M mode. On a device it raises an access fault.

Cycles to clear a page of 4 KiB, by the memory latency in cycles, with 4 issues. The lines that have to leave the cache are dirty, and a `fence` ends the measurement:

| | 10 | 30 | 60 | page already in the cache |
|---|--:|--:|--:|--:|
| `cbo.zero` | 712 | 712 | 712 | 651 |
| loop of `sd` | 995 | 1110 | 1197 | 530 |

**Address translation.** Page tables are walked by hardware through the data cache.
A and D bits are not set by hardware (Svade): a clear bit raises a page fault. A first-level
TLB only hits if the permission check passes too, so every fault is confirmed by a new walk.
A new entry removes all entries that overlap its page, so never more than one matches. If software replaces small pages by a
large one without `sfence.vma`, an access uses the old or the new translation, as the specification demands, and no mixture.
A page of 64 KiB (Svnapot) takes one entry of a first-level TLB. The second level only holds cached pages of 4 KiB; all others are found
by a walk.

**Memory types (Svpbmt).** With `PBMTE` in `menvcfg` an entry of a page table can mark a page as not cached (NC) or as a device (IO).

* Both types work in the same way: loads and stores go around the cache like accesses to a device, one after the other and in the order of the
  program. This is stricter than NC asks for, and slower.
* `lr`, `sc` and atomics raise an access fault on such a page. `cbo.zero` works if the page lies in the main memory: the line of zeros appears in the cache, and
  is written back and removed at once.
* `cbo.clean`, `cbo.flush` and `cbo.inval` work on the line in the cache, because another page may have brought it there. Before memory gets
  one of these types, software has to flush it from the cache.
* Instructions are always fetched through the I-cache, whatever the type of their page is.

**Svinval.** `sinval.vma` has to have an effect only after the next `sfence.inval.ir`. So `sinval.vma` and `sfence.w.inval` do
nothing, and `sfence.inval.ir` does the work of an `sfence.vma`: it waits for all earlier stores and empties the TLBs, once for any
number of pages. An `sfence.vma` also empties them completely, whatever its operands are.

**Small extensions.** They need no hardware behind the decoder:

* Zcb: each instruction is expanded to one of the base instruction set, Zba, Zbb or M.
* Zimop: `mop.r.n` and `mop.rr.n` write zero and do not wait for their operands. Zcmop: `c.mop.n` does nothing.
* Zawrs: `wrs.nto` and `wrs.sto` end at once, as if the wait had been cut short, which the specification allows at any time. No other
  hart can write to the reserved memory, so only an interrupt could end a real wait. They never reach a time limit, so `mstatus.TW`
  does not make them trap.

**Event counters (Zihpm, Sscofpmf, Smcntrpmf).** `mhpmcounter3` to `mhpmcounter10` count events of all parts of the core, see [performance-counters.md](performance-counters.md) for the
list and how to find with it what limits a program.

* Every unit has registers for its events. The choice of each counter and the addition take one more cycle each, so an event is in its counter a few cycles after it has happened.
  The mode in which it happened travels with it, for the filters.
* The counters are 64 bits wide. Some events add more than 1 in a cycle, such as the number of reads that are open on the bus.
* `linux/tessara_rv64.dts` tells OpenSBI the numbers of the events. `perf_event_open` in Linux can then count and take samples.

**Addresses that do not exist.** Virtual addresses have 39 bits and physical ones 40. An address with other upper bits must fault
and must not be cut to a valid one.

* The load queue keeps all 64 bits, because a load that faults on port 1 runs again on port 0, which reports the exception.
* A program counter has 40 bits. The target of a jump, `mepc`, `sepc`, `mtvec`, `stvec` and `dpc` keep an invalid address
  invalid: it becomes another 40-bit address that has no translation and no memory (`pc_fit` in `lv_pkg.sv`). The fetch then faults.
  `mepc` holds these 40 bits after that fault, not the 64 that software wrote.

**Pointer masking (Smmpm, Smnpm, Ssnpm).** A program can keep a tag in the upper bits of its pointers. The field `PMM` of `mseccfg`, `menvcfg` and
`senvcfg` says for the data accesses of M, S and U mode whether the upper 7 bits of an address are ignored, the upper 16 or none.

* The mode whose rights an access has counts. With `MPRV` this is the mode in `MPP`. While `MXR` is set nothing is masked below M mode, neither loads nor
  stores, with and without translation.
* The ignored bits become copies of the highest bit that is left, or zeros if the address is not translated. The result has to be an address that exists, as
  above: with 7 bits a tag in bits 63 to 57 is ignored, but one in bits 56 to 48 still raises a fault.
* Loads, stores, atomic instructions and cache operations are masked, also when they come from the program buffer of the debugger. Not masked are fetches, the reads of
  page tables, the operands of `sfence.vma` and `sinval.vma`, and what software writes to a CSR.
* `mtval` and `stval` report the address after the masking, as the specification demands for all addresses that the hardware writes to a CSR.
* The lower 40 bits of an address stay as they are, and the TLBs, the store queue and the caches need no others. So the masking is no step on the way of an address. Only the check
  of the upper bits in M2 leaves out those that are ignored, and the address for `mtval` is made behind M3, where nothing else happens with these bits.
  The assertion `a_pmc` in `lv_lsu.sv` checks that both agree.
* `lv_csr` chooses the setting together with the rest of the translation context. The instructions behind a write to a CSR and behind a change of the mode start
  after it, so they see the new setting without a fence. The assertions `a_lvc` and `a_svc` check this for every load and store that retires.
* `PMM` = 1 is reserved and becomes 0. `mseccfg` has no other field, because there is no Smepmp.
* `linux/tessara_rv64.dts` names the extensions. From version 6.13 on Linux lets each program choose the number of bits with `prctl(PR_SET_TAGGED_ADDR_CTRL)`, and then
  `linux/hwtest.c` tests it. Version 6.12, which `make linux-image` builds, does not know them.

**Bus errors.** The specification leaves open how they are reported.

| Access | Answer of the core |
|--------|--------------------|
| fetch, load, `lr`, uncached load, read of a page table | access fault with the address of the instruction or access |
| atomic instruction | store access fault; the memory is not changed |
| store to a line that cannot be read | the store is lost, without a report. It was committed before the miss |
| write-back of a line, uncached store | the error response is ignored |

No cache keeps a line that arrived with an error, so an instruction that is tried again asks the bus again.

**Physical memory protection.** Every access is checked with its physical address, whether translation is on or not:
fetches in F2, loads and stores in M3, and the reads of page tables, which count as reads of S mode.
`lv_pmp.sv` compares all entries in parallel, and the first one that matches decides.

* 16 entries can be written, set by `PMP_N` in `lv_pkg.sv` (1 to 64). The other registers of the 64 in the specification read as zero.
* Regions are multiples of 4 KiB (TOR and NAPOT). NA4 does not exist, a write of it selects NAPOT. Only page numbers are
  compared, because no access crosses a page; the prefetchers do not leave one either.
* Locked entries also bind M mode and stay until reset. There is no Smepmp.
* After reset all entries are off. S and U mode then have no access to memory at all, so firmware must open it. OpenSBI does.
* The results are not kept in the TLBs. But a translation depends on the right to read its page table, so writing a PMP
  register empties the TLBs. Like every CSR write it also restarts the instructions behind it.
* A load that is refused is treated like a miss for its consumers, so data of a protected region never get into another instruction.
* The check of a fetch is too late to stop a miss from taking a fill buffer. The buffer is given back in the next cycle,
  before the request is on the bus (assertion `a_pmp` in `lv_frontend.sv`).

**Debugging.** `lv_dbg.sv` holds the JTAG port and a debug module after the RISC-V External Debug Specification 1.0, for one hart.

* The core halts between two instructions: on request (it uses the way of an interrupt through the reorder buffer), after one
  instruction (single step), at an `ebreak` if `dcsr` says so for this privilege mode, or directly after a reset.
* A halted core fetches from the debug module, at address 0x800. A command to read or write a register is a program of four
  instructions there; `x8` is kept in a private CSR meanwhile. Integer, floating-point and control registers, 32 or 64 bits.
* Memory is accessed by the four-word program buffer, with the caches and address checks of the core. With `abstractauto`
  every read of the data register starts the next access.
* An exception in debug mode ends the program and is reported as command error 3. It leaves `mepc`, `mcause` and `mtval` alone.
* Counters stop in debug mode; `mtime` does not, it is outside of the core.
* JTAG is sampled with the core clock. A system that stops this clock in WFI has to start it when `dbg_clk_req` rises, see
  [interfaces.md](interfaces.md#other-ports).
* In simulation Spike also follows the instructions in debug mode. Resets by the debugger and compressed instructions in the
  program buffer are the exceptions.

**FP result bus.** See [interfaces.md](interfaces.md#floating-point-unit). The result cycle
is reserved at issue, so units with different latencies share one port without arbitration.

**Half precision.** Zfhmin has no arithmetic: programs convert half-precision numbers to single or double precision, and the results back. So
half precision is no third format for the pipeline. The issue queues, the table of latencies and the interface of the floating-point unit know only single and
double. The conversions from and to half precision are operations of their own (`FP_H2F`, `FP_F2H`), which carry the format of the other side and have its latency, 3 cycles. Only
the conversion unit, the two moves and the decoder know the format. `flh` differs from `lh` in the bits above the number, which are ones,
and `fsh` is an `sh` that reads the other register file. Both use the store queue like all others, so a load gets its data from an earlier store of any kind.
Every other instruction with this format needs Zfh and is illegal, as in Spike.

**In-order issue (`OOO=0`).** Every issue queue offers its oldest entry, the memory queue also the next one if it is a load, and
names the oldest entry that cannot go. `lv_core` takes an offer if nothing older has to wait and if it is among the `ISSUE`
oldest ones. An instruction issued after a consumer of an unconfirmed load takes over that load as a dependence. If the load has no
hit, both go back to their queues and start again in order. An assertion checks in every cycle that no instruction has been
issued before an older one. This mode is meant for comparisons, see [benchmarks.md](benchmarks.md); no layout has been made with it.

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
* The load and store queues learn one cycle late how many of their entries have been committed (`lcn`, `scn`). A flush in
  between spares these entries, and a `fence` waits for them. Performance: 0.2 % less CoreMark.
* The choice of the integer queue uses the occupancy of the cycle before.
* The decoder checks whether an instruction is legal on the word as it was fetched, beside the expansion of the compressed ones:
  `lv_decode` uses `lv_decode_32` twice. Behind the expansion these checks made the decoder one of the slowest paths.
* The conversion of an integer chooses its operand with two bits of the operation number, without decoding it first.
* The conversion unit takes its operand apart in all three formats at the same time, and rounds in all three. A one-hot choice follows. The exponent gets
  the bias of the result in the first stage, together with the bias of the operand, so there is no adder in front of the rounding.
* The leading-zero count of the FMA ends at a marker bit where the exponent does, so no comparison
  comes before the normalisation shift.
* The next fetch address is the latest signal of the front end and goes to all its memories. It is chosen one-hot from
  candidates that are complete, including the hash for the tagged tables. The memories stand far apart, so each group of them
  makes this choice on its own (`lv_f0mux`), at the place where it stands.
* Decisions that come late only set valid bits and move pointers: whether a group is dispatched, and whether a fetch has hit. The
  data are written before that into entries that are free anyway, in the ROB, the load and store queues, the issue queues and the
  instruction buffer. If the group does not go, the next cycle writes the same entries again. The assertions `a_all`, `a_free`
  and `a_cap` check this.
* What depends on how many slots of a group go is prepared for each slot that could be the first to stay: tails, room and
  the registers taken from the free list. The late signal selects one of them. `a_tail` compares the tails with the sums.
* Whether a mispredicted branch kills an instruction is compared with the branch of every branch unit. That does not have to wait
  until the older of two branches has been found.
* A register with readers all over the core has a copy for each group of them. The copies are modules of their own (`lv_dup`),
  otherwise the synthesis joins them again.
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
  places the flip-flops as an array (`syn/platforms/nangate45/pnr/array.tcl`); without that, the wires do not fit.
  Simulation uses a plain array instead, because the gates of the tiles make it several times slower.
  A build with `DEFS=+define+LV_RF_TILES` simulates the tiles and compares every read with that array.
* The latency of a floating-point operation is decoded before it enters the queue, one-hot
  (`fpp_t.lat`): it selects the slot in the result pipeline directly.
* The D-cache keeps the set of a missed line in a register (`pset`) from the moment the request starts. The state of this set is read into registers
  (`rv`, `rd`, `rt`, `rp`) before the victim is chosen, and the ways of lines that have to stay are kept with them, so nobody compares tags at that moment.
* The D-cache decodes the way, the miss register and the beat of a write one stage before the memories are addressed.
* The instruction buffer pops without arithmetic. The four halfwords in view are marked by one-hot registers that only
  rotate, and each halfword stores its valid bit, whether an instruction that starts there has 16 bits, and where the
  prediction ends. The number of entries learns of a pop one cycle later, for the push side only.
* Writes of the predictor tables wait while the same row could be read. Their row is compared with every candidate for
  the next fetch address, and the choice between the candidates selects the result.
* Do not take bits directly from an element of an array of vectors if these do not start at bit 0
  (`mline[i][11:6]` with `logic [39:6] mline [4]`). Read the element into a wire first. Yosys 0.52 and
  0.62 connect wrong bits here, mostly without a warning. `syn/common/scripts/flow.py` refuses such code.
* Do not use a signed value as an index. `WW'(1 << i)` keeps the sign, so with three bits it is negative from 4 on. Verilator
  reads the bit that was meant, Yosys an undefined one. `syn/common/scripts/synth.sh` refuses such code.
* Do not write elements that a signal selects together on the left side of an assignment, as in `{a[i], b[i]} <= x`. Yosys stops with a message about
  the reset. `syn/common/scripts/synth.sh` refuses this as well.

**Longest paths** of `lv_top` with 2 issues in the synthesis without wires, 1.557 ns in all:

| Period needed | Path |
|---------------|------|
| 1.55 ns | data of the BTB into the fetch stage. The memories start to read at the falling clock edge, 0.6 ns after the rising one (see [layout.md](layout.md)). Only one gate follows, so other gate sizes do not help |
| 1.53 to 1.54 ns | data of the I-cache and the second-level TLB, in the same way |
| 1.54 to 1.55 ns | an instruction on its way into a queue: its operands are compared with the results announced in this cycle, for its ready bits |
| 1.53 to 1.54 ns | first and third stage of the multiply-add units |
| 1.54 ns | integer to floating point, first stage: absolute value, leading zeros, shift |
| 1.52 ns | result of a multiply-add to the operands of the next floating-point operation |
| 1.52 ns | eviction from the D-cache |

The BTB limits the core with 1 issue as well, at the same 1.557 ns. With 4 issues two other paths of the front end take 1.567 ns: the check of a direct jump
in the rename stage, which corrects the entry of the BTB, and the instruction buffer, which finds the next four instructions and frees their places.

The gate sizing is a random search. Four different seeds all give 1.557 ns with 1 and 2 issues, and 1.557 to 1.567 ns with 4. The RTL before the last
extensions of RVB23 is nearly the same, and there the same seeds gave 1.557 to 1.621 ns. Differences of this size between two versions mean little.

About 2,000 of the 85,100 registers need more than 1.5 ns with 2 issues, and 4,800 of 115,900 with 4, spread over all units. A shorter period
would need changes nearly everywhere, and faster memories first.

## Limits

* The issue width limits the list search loops of CoreMark: they reach two instructions per cycle (six
  instructions in 3 cycles), so more load ports would not help them. `ISSUE=4` does.
* One store starts per cycle: on its own port with 4 issues, on load port 0 with 1 and 2.
* Copies larger than the cache are limited by the lines that can be on their way at the same time (`LV_MSHR_N`), see
  [benchmarks.md](benchmarks.md#miss-registers).
* The debug module has no triggers (hardware breakpoints and watchpoints), no access to the bus while the core runs, and no
  abstract command for memory.
* Memory protection has regions of 4 KiB and more, and no Smepmp.
* Misaligned loads and stores trap, and firmware or the kernel emulates them. **A misaligned `flh` or `fsh` in any program stops the whole system with
  OpenSBI 1.7:** it takes the two instructions of Zfhmin for vector instructions and reads a vector register that this core does not have ("Failed to
  access CSR 0xc20 from M-mode"). The source of version 1.9 has the same code. The way out is a kernel that asks OpenSBI to pass these traps on (SBI
  extension FWFT, feature `MISALIGNED_EXC_DELEG`). In the simulation with OpenSBI 1.7 the traps then arrive in S mode, and nothing stops. Linux 6.16 asks
  for it and sends such a program the signal `SIGBUS`, because it does not emulate the two instructions either. Linux 6.12, which `make linux-image`
  builds, does not ask.
* No second-level cache and no coherence with other bus masters: single core only,
  and DMA needs cache maintenance by software, with the instructions of Zicbom, or pages that are not cached.
* A load that needs the data of the store directly before it takes about 10 cycles.

## Size on an FPGA

The core is made for a standard cell library. [fpga.md](fpga.md) has a complete system for a Kintex UltraScale+ XCKU5P with 1 or 2 issues. There
Vivado needs 66,503 LUTs for the core with 1 issue and 127,969 with 2 issues, with the two options at the end of this section.

The estimate from before that, with the default options for `lv_core` with its memories:

| | LUTs | Registers |
|---|---|---|
| XCKU5P has | 216,960 | 433,920 |
| `ISSUE=1` | 164,000 (75 %) | 55,000 (13 %) |
| `ISSUE=2` | 245,000 (113 %) | 77,000 (18 %) |
| `ISSUE=4` | 428,000 (197 %) | 116,000 (27 %) |

The LUTs are those that the gates of the ASIC synthesis need when Yosys puts them into LUTs with six inputs (`abc -lut 6`). LUTs with
one or two inputs are not counted, on the assumption that they fit in beside others. The core needs no DSP blocks, its multipliers
are adder trees, and about 47 block RAMs (36 Kb) with 2 issues. The largest part is the operand and result multiplexers
(`lv_aomux`, about a quarter).

Yosys' own FPGA flow (`synth_xilinx`) needs far more: 183,000, 317,000 and more than 639,000 LUTs. It does not see that an index
such as `bank * 36 + column * 4` into a packed array has few possible values, and builds a selector for every bit position. With 4
issues the instruction buffer grows from 7,100 to 53,000 LUTs that way. Vivado does better, see above.

Two options make the core smaller on an FPGA without any other difference. By the count of Yosys, with 4 issues:

| | Option off | Option on |
|---|---|---|
| `LV_RF_LUTRAM=1`: registers in LUT RAM | 140,000 LUTs | 29,000 LUTs |
| `LV_MUL_DSP=1`: multipliers in DSP slices | 22,000 LUTs | 30 DSPs |

Smaller queues save more, see the options in [interfaces.md](interfaces.md#options).
