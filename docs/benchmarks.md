# Benchmarks

Performance of the core for 1, 2 and 4 instructions per cycle, in order and out of order, and for different sizes of the
branch target buffer (BTB), the store queue, the store buffer and the reorder buffer.

[performance_matrix.png](performance_matrix.png) shows the main tables on one page, with clock, power and area of the layouts.

In short:

- **CoreMark/MHz**, `-O2` / `-O3`: 3.28 / 3.47 with 1 issue, 5.84 / 6.07 with 2 and 8.23 / 8.46 with 4. [Clang](#coremark-with-clang) reaches
  4.34, 7.39 and 10.50.
- **Embench-IoT** 2.0, `-O2`: [1.52, 2.58 and 3.68 times](#embench-iot) the speed of a Cortex-M4 at the same clock with 1, 2 and 4 issues.
- **Over all 12 programs** 2 issues are 61 % faster than one, and 4 issues 27 % faster than two.
- **Issue order**: out of order is worth 6 %, 30 % and 48 % over all programs at 1, 2 and 4 issues, for CoreMark more.
- **BTB and store buffer** are needed: without the BTB the core loses 37 to 56 % of its speed, without the store buffer 25 to 49 %.
- **Sizes**: the defaults are large enough for these programs. Doubling any of them adds 0.6 % at most over all programs or, for
  the reorder buffer, to CoreMark. Only Dhrystone gains clearly from a store queue of 32 entries.

## Configurations

| Option of `make` | Macro | Values | Default |
|---|---|---|---|
| `ISSUE=` | `LV_ISSUE` | 1, 2, 4 | 4 |
| `BTB=` | `LV_BTB_N` | 0, or 64 to 16384 entries, power of two | 2048, with `ISSUE=1` and `2` 1024 |
| `SQ=` | `LV_SQ_N` | 4 to 64 entries, power of two, at least twice `ISSUE` | 16 |
| `SB=` | `LV_SB_N` | 0, or 2 to 64 entries, power of two | 8 |
| `DC=` | `LV_DC_WAYS` | [size of the D-cache](#data-cache) in KiB: 16, 32, 64 | 32, with `ISSUE=1` and `2` 16 |
| `ROB=` | `LV_ROB_N` | 4 to 256 entries, power of two, at least twice `ISSUE` | 128, with `ISSUE=2` 64, with `ISSUE=1` 32 |
| `OOO=` | `LV_OOO` | 1: out of order, 0: in order | 1 |

The options can be combined, for example `make coremark ISSUE=2 BTB=4096 SB=16`. Every combination is
built in its own directory. Other values stop the build with a message.

* **BTB**: remembers where taken branches and jumps go. Two ways; the entries are the total of all ways and banks.
* **Store queue**: holds a store from dispatch until it has left for the store buffer, which is after its commit.
* **Store buffer**: holds committed stores until the D-cache has taken them, also while a missing line is loaded. An entry
  has 16 bytes, and stores to the same 16 bytes share it. The RTL calls it write buffer.
* **Reorder buffer**: holds every instruction from dispatch to commit, so it limits how far the core looks ahead.

**`OOO=0`** makes the core issue strictly in program order. An instruction starts only if every older one has started or
starts in the same cycle, and at most `ISSUE` instructions start in a cycle. One that has to wait holds up all younger ones.
If a load turns out to miss the D-cache, everything issued after the first instruction that needs its result starts again.
Everything else is the same in both modes: caches, branch prediction, pipeline length, register renaming, and loads that
miss without stopping the core until their result is needed. The comparison therefore shows what the order of issue alone is
worth. A core designed for in-order issue would be smaller, and it could have a shorter pipeline.

The value 0 leaves a structure out:

* **`BTB=0`** removes the BTB and its memories. The core then predicts no taken branch at the fetch. Decode finds direct
  jumps, and conditional branches that the direction tables call taken (`LV_BR_LATE`); each of them costs about half as much as a mispredicted branch.
  Returns are followed there, too, with the address from the return stack. Other indirect jumps cost a full misprediction every time.
* **`SB=0`** removes the store buffer. One register is left, through which a store goes to the D-cache. The next store
  leaves the store queue only when it has been written, and stores are not merged.

The issue width also sets the other sizes. They have macros of their own, see [interfaces.md](interfaces.md#options).

| | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| Instructions fetched per cycle, bytes | 16 | 16 | 32 |
| Decoded, renamed, committed per cycle | 1 | 2 | 4 |
| Integer ALUs | 1 | 2 | 4 |
| Branches resolved per cycle | 1 | 1 | 2 |
| Loads per cycle | 1 | 2 | 2 |
| Stores per cycle | on the load port | on a load port | 1, on [a port of its own](#a-port-for-store-addresses) |
| Instructions started per cycle, at most | 3 | 5 | 8 |
| Reorder buffer | 32 | 64 | 128 |
| Integer physical registers | 64 | 96 | 128 |
| Load queue | 16 | 32 | 32 |
| Memory issue queue | 8 | 12 | 24 |

The I-cache has 32 KiB everywhere. The [D-cache](#data-cache) has 16 KiB with 1 and 2 issues and 32 KiB with 4. There is no second level.

## Method

* RTL simulation with Verilator. The numbers are clock cycles of the RTL, not of a model.
* Memory answers 60 cycles after a read request, then delivers 16 bytes per cycle. [DDR5 memory](#ddr5-memory) has its own section.
* GCC 15.2, `-march=rv64gc_zba_zbb_zbs_zicond`, `-O2`. The flags of the second CoreMark line are in `sw/coremark.mk`.
* CoreMark is the 2K performance run with 10 iterations, and its check values are compared. The rules ask for
  at least 10 seconds, so these are not official scores.
  With 100 iterations the branch predictor has learned more: 3.29, 5.89 and 8.37 CoreMark/MHz with 1, 2 and 4 issues and `-O2`,
  3.49, 6.16 and 8.66 with the second line of flags.
* The programs are the same files for all configurations. All memories start with zeros, so a run can be repeated exactly.
* One structure is changed at a time. The others keep their defaults, which are **bold** in the tables.
* "Speed" is the geometric mean over the 12 programs (both CoreMark builds and ten kernels), relative to the default of
  the same issue width.
* The tables were measured with 4 [miss registers](#miss-registers) in the D-cache. There are 8 now: `memcpy` is 41 to 55 % faster and `spmv` 1 to 4 %. Of the other programs only two
  change by more than 1 %, `median` (-4.7 %) and `vvadd` (-1.3 %) with 4 issues.
* With 4 issues the tables were measured with a [D-cache](#data-cache) of 16 KiB. The core has 32 KiB now, which makes it 2.3 % faster over the 12 programs.
* With 4 issues the tables were measured without the [port for store addresses](#a-port-for-store-addresses), which has been added since then (`LV_NSP=0` leaves it out). It makes the
  core 1.5 % faster over the 12 programs.
* Results per cycle say nothing about the clock. A wider core or a larger buffer can cost clock frequency; see
  [Clock and area](#clock-and-area).

## Issue width

<!-- table scores -->
|  | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| CoreMark/MHz, `-O2` | 3.28 | 5.84 | 8.23 |
| CoreMark/MHz, `-O3` and unrolling | 3.47 | 6.07 | 8.46 |
| Dhrystone, DMIPS/MHz | 1.96 | 3.55 | 5.05 |
| Speed over all 12 programs, 2 issues = 1.00 | 0.62 | 1.00 | 1.27 |
<!-- end -->

<!-- table ipc -->
| Program | Instructions | IPC, 1 issue | 2 issues | 4 issues | Mispredicts per 1000, 2 issues | 4 issues |
|---|--:|--:|--:|--:|--:|--:|
| coremark -O2 | 2,980,778 | 0.98 | 1.74 | 2.45 | 2.3 | 2.4 |
| coremark -O3 | 2,814,539 | 0.98 | 1.71 | 2.38 | 2.4 | 2.5 |
| dhrystone | 144,519 | 0.99 | 1.80 | 2.56 | 0.5 | 0.6 |
| median | 3,995 | 0.74 | 1.07 | 1.43 | 43.3 | 40.8 |
| multiply | 23,611 | 1.00 | 1.99 | 3.44 | 2.2 | 2.6 |
| qsort | 122,911 | 0.54 | 0.67 | 0.74 | 48.3 | 49.1 |
| rsort | 146,578 | 0.94 | 1.68 | 1.94 | 0.5 | 0.6 |
| towers | 3,246 | 0.89 | 1.28 | 1.19 | 18.4 | 19.0 |
| vvadd | 2,411 | 0.99 | 1.96 | 3.77 | 14.5 | 17.6 |
| memcpy | 5,515 | 0.40 | 0.49 | 0.48 | 2.8 | 3.3 |
| mm | 24,480 | 1.00 | 1.52 | 1.55 | 0.7 | 0.7 |
| spmv | 28,797 | 0.82 | 1.38 | 1.67 | 18.6 | 20.1 |
<!-- end -->

- CoreMark uses the width well: 78 % more with the second issue, another 41 % with four (`-O2`).
- `multiply` and `vvadd` come close to the limit: 3.44 and 3.77 instructions per cycle with 4 issues.
- `memcpy`, `mm` and `towers` gain at most 2 % from 4 issues or get up to 7 % slower. `memcpy` waits for the memory: the
  copy loop in the table below moves 1.2 to 1.3 bytes per cycle at every width. The number of loads per cycle is two for both.
- `qsort` and `median` have 37 to 49 mispredictions for every 1000 instructions. More issues do not shorten these waits.

### CoreMark with Clang

A good part of the score is the work of the compiler. `make coremark` also builds CoreMark with Clang, if there is one with the RISC-V target, with
`-O3 -mllvm -inline-threshold=1000 -mtune=sifive-p670`. The same measurement with Clang 23.1.8, 10 iterations:

| | Instructions | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|--:|
| CoreMark/MHz, GCC `-O2` | 2,980,778 | 3.28 | 5.84 | 8.23 |
| CoreMark/MHz, GCC `-O3` and unrolling | 2,814,539 | 3.47 | 6.07 | 8.46 |
| CoreMark/MHz, Clang | 2,230,781 | 4.34 | 7.39 | 10.50 |
| Instructions per cycle, Clang | | 0.97 | 1.65 | 2.34 |

- Clang is 22 to 25 % faster than the better set of GCC flags. It needs 21 % fewer instructions, and the core executes about as many of them per
  cycle. The tuning for the P670 mainly unrolls more loops.
- The gain comes from the compiler, not from the core. Compare scores of different cores only with the same compiler and flags. All other
  tables in this document, and the speed over the 12 programs, use GCC.

Latencies and rates from `sw/bench/latency.c`:

<!-- table micro -->
|  | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| load to use, L1 hit (cycles) | 3.00 | 3.00 | 3.00 |
| load to use, memory (cycles) | 74.00 | 74.00 | 74.00 |
| integer ALU instructions per cycle | 0.87 | 1.74 | 2.33 |
| loads per cycle, L1 hits | 0.88 | 1.77 | 1.99 |
| list search (cycles per element) | 6.26 | 3.24 | 3.55 |
| store to load forwarding (cycles) | 10.99 | 10.97 | 10.97 |
| fmadd.d latency (cycles) | 5.00 | 5.00 | 5.00 |
| mul latency (cycles) | 3.00 | 2.98 | 2.97 |
| memory read (bytes/cycle) | 1.78 | 3.16 | 3.16 |
| memory write (bytes/cycle) | 1.72 | 1.72 | 1.72 |
| memcpy (bytes/cycle) | 1.30 | 1.20 | 1.31 |
<!-- end -->

## A port for store addresses

With 4 issues the core can start eight instructions in one cycle: four integer instructions, two loads, one store and one floating-point instruction. The
store has a port of its own for that, see [architecture.md](architecture.md#how-the-main-mechanisms-work). Without the port (`make ... DEFS=+define+LV_NSP=0`) it takes
the place of a load, and at most seven instructions start.

<!-- table port -->
| Program | Cycles without the port | with the port | Speed | Cycles that start more than 4 instructions |
|---|--:|--:|--:|--:|
| coremark -O2 | 1,214,925 | 1,200,256 | +1.2 % | 11.0 % |
| coremark -O3 | 1,182,509 | 1,171,816 | +0.9 % | 8.0 % |
| dhrystone | 56,356 | 56,277 | +0.1 % | 10.4 % |
| median | 2,785 | 2,846 | -2.1 % | 3.4 % |
| multiply | 6,865 | 6,850 | +0.2 % | 1.6 % |
| qsort | 166,834 | 165,517 | +0.8 % | 2.3 % |
| rsort | 75,481 | 73,046 | +3.3 % | 8.2 % |
| towers | 2,722 | 2,399 | +13.5 % | 0.9 % |
| vvadd | 639 | 625 | +2.2 % | 4.8 % |
| memcpy | 11,504 | 11,503 | 0.0 % | 2.5 % |
| mm | 15,835 | 15,837 | 0.0 % | 0.5 % |
| spmv | 17,274 | 17,614 | -1.9 % | 4.6 % |
| **all 12 programs** | | | **+1.5 %** | |
<!-- end -->

- The gain is small. Four instructions are renamed and committed per cycle, so more than four can start only when others have waited before.
- Programs that load and store at the same time gain most: `towers`, which saves registers all the time, and `rsort`.
- The short programs also depend on what the branch predictor contains at the start. With random contents instead of zeros the port is worth +2.4 % over the 12 programs,
  `towers` gains +16.1 %, and `median` +4.5 % instead of -2.1 %.
- The memory queue takes two new instructions per cycle. Three (`LV_IQ_MEM_E=3`) bring nothing: -0.9 % over the 12 programs, -0.2 % for CoreMark.
- [Embench-IoT](#embench-iot) gains nothing on average: 3.68 with the port and 3.67 without. The single programs are between -1.8 % (`statemate`) and +3.9 % (`sglib-combined`).
- Beside the port a store can join an entry of the store buffer that is just being written, see [architecture.md](architecture.md#how-the-main-mechanisms-work). Before, it had to
  wait, and with the port that happened so often that `statemate` was 7.4 % slower than without. Joining changes the score of
  Embench-IoT by +0.4 %; most of all `statemate` +6.1 %, `picojpeg` +1.0 %, `wikisort` +0.8 %; the least is -0.3 % (`slre`). CoreMark changes by +1.0 % and +0.5 % (`-O2`, `-O3`, 10 iterations),
  but that is mostly luck with the branch prediction: with the same number of mispredicted branches it would be +0.1 % and 0.0 %.
- In the synthesis the port costs 1.6 % more logic (2,402 instead of 2,365 kGE). The clock is 642 MHz with the port and 642 MHz without, the best of four random starts of the sizing for both.
- `sw/tests/eight.S` shows that eight instructions do start in one cycle. None of the 12 programs gets that far; seven is the most.
- The tables for 4 issues in the other sections were measured with `LV_NSP=0`, and so were clock, power and area [after the layout](#after-the-layout).

## Miss registers

A miss register holds a line on its way from the memory to the D-cache, an evict buffer a changed line on its way back. There are 8 and 4 of them (`LV_MSHR_N`, `LV_EV_N`), and the
prefetcher reads up to 6 lines ahead (`LV_PS_DEG`). Before, it was 4, 2 and 3 lines. These programs (`sw/bench/membw.c`) work on arrays of 64 KiB, four times as much
as the D-cache of 16 KiB with which this table was measured. The memory answers after 60 cycles and moves 16 bytes per cycle; the bytes are those that the program loads and stores.

<!-- table miss -->
| Bytes per cycle | 4 issues, before | **8 registers** | 16 | 2 issues, before | **8** | 1 issue, before | **8** |
|---|--:|--:|--:|--:|--:|--:|--:|
| read every word | 3.14 | 3.48 | 4.18 | 3.13 | 3.37 | 1.78 | 2.84 |
| read one word of each line | 3.04 | 6.07 | 9.07 | 3.03 | 6.05 | 3.04 | 6.05 |
| read lines in random order | 3.15 | 6.26 | 8.64 | 3.14 | 5.02 | 2.84 | 2.84 |
| write | 1.79 | 3.60 | 4.23 | 1.79 | 3.60 | 1.80 | 3.57 |
| copy | 2.55 | 3.69 | 4.20 | 2.60 | 3.57 | 2.49 | 3.32 |
| `a[i] = b[i] + s * c[i]` | 2.50 | 3.90 | 4.65 | 2.52 | 4.01 | 1.84 | 3.62 |
| change lines in random order | 2.84 | 4.52 | 4.64 | 2.85 | 3.79 | 2.22 | 2.25 |
| code without branches | 1.64 | 1.64 | 1.64 | 1.61 | 1.62 | 1.53 | 1.53 |
| write, writes take 60 cycles as well | 1.72 | 3.14 | 3.28 | 1.72 | 3.14 | 1.72 | 3.12 |
| copy, the same | 2.26 | 3.53 | 3.81 | 2.45 | 3.53 | 2.38 | 3.32 |
| read one word of each line, DDR5-4800 | 4.49 | 8.39 | 8.47 | 4.48 | 8.36 | 4.49 | 8.16 |
| read lines in random order, DDR5-4800 | 4.40 | 8.13 | 8.98 | 4.33 | 5.90 | 3.51 | 3.60 |
| write, DDR5-4800 | 2.31 | 3.81 | 4.08 | 2.32 | 3.85 | 2.30 | 3.83 |
| copy, DDR5-4800 | 2.87 | 3.78 | 4.05 | 2.84 | 3.89 | 2.77 | 3.42 |
<!-- end -->

![Bytes per cycle with 4, 8 and 16 miss registers](miss_registers.png)

- **What limits.** A line is 64 bytes, and its register is in use for about 84 cycles. So 4 registers get 3 bytes per cycle from this memory, 8 get 6, and
  16 get 9, as long as the program finds enough misses ahead.
- **Finding them** is the limit for the others. The load queue has room for 32 loads: four lines when a program reads every word. What comes on top is the work of the prefetcher.
  With 1 issue the queue holds only 16 loads, two lines, so the prefetcher helps more there. The loop over lines in random order does not gain with 1 issue, because the 32 entries
  of the reorder buffer hold only three rounds of it, with 10 instructions each.
- A program that writes a line gets half as much as one that reads it: the line comes from the memory first and goes back later. `cbo.zero` avoids the first way.
- A list in random order takes 74 cycles for a line at every size. Each load needs the result of the one before, so there is never more than one miss.
- **Over the 12 programs** the core is 3.8, 3.1 and 2.6 % faster with 1, 2 and 4 issues. Nearly all of that is `memcpy` with +55, +41 and +41 %; `spmv` gains 1.7, 1.0 and 3.7 %.
  The others work in the cache. `median` loses 4.7 % with 4 issues: in this short program 37 more branches are predicted wrong, only because results come at other times.
- **Embench-IoT** changes by +0.3 % with 4 issues (3.74 before, 3.75 now, all memories starting with zeros). The largest changes: `xgboost` +4.6 %, `huffbench` +1.2 %, `qrduino` -0.2 %.
- If the memory also takes 60 cycles to answer a write, `write` and `copy` lose less with 4 evict buffers: 3.14 and 3.53 bytes per cycle instead of 1.72 and 2.26.
- **16 registers** (`make ... DEFS="+define+LV_MSHR_N=16 +define+LV_PS_DEG=12"`) add 0.8 % over the 12 programs, `memcpy` 16 %. The bus then needs 5 bits for the ID.
- **Clock and area**, from the same synthesis as [below](#clock-and-area), mean of four random starts: 8 registers and 4 evict buffers instead of 4 and 2 cost 47, 54 and about 40 kGE with
  1, 2 and 4 issues, the 8 event counters with their 105 events another 10, 15 and 5 kGE. The cores have 1,159, 1,608 and 2,449 kGE now. With 1 and 2 issues the clock stays at 642 MHz.
  With 4 issues the best of the four is 621 MHz instead of 642. The longest path is the same as before, from a mispredicted branch to the reorder buffer, and has no part of the new logic.
- With `sw/include/tessara_pmu.h` a program can count for itself how many misses are open and how often one has to wait, see [performance-counters.md](performance-counters.md).
- The tables in the other sections were measured with 4 registers.

## Data cache

The D-cache has 16 KiB with 1 and 2 issues and 32 KiB with 4. `DC=16`, `DC=32` or `DC=64` chooses the size (`LV_DC_WAYS`, ways of 4 KiB). The programs in this table change with it:

<!-- table dcache -->
| Cycles with 4 issues | 16 KiB | **32 KiB** | 64 KiB | Speed, 32 KiB | Speed, 64 KiB |
|---|--:|--:|--:|--:|--:|
| rsort | 72,858 | 60,084 | 60,084 | +21.3 % | +21.3 % |
| memcpy | 8,180 | 7,794 | 7,794 | +5.0 % | +5.0 % |
| spmv | 16,991 | 16,544 | 14,822 | +2.7 % | +14.6 % |
| **all 12 programs** | | | | **+2.3 %** | +3.2 % |
| xgboost | 2,979,809 | 2,646,611 | 2,531,406 | +12.6 % | +17.7 % |
| huffbench | 1,228,313 | 1,267,376 | 1,267,376 | -3.1 % | -3.1 % |
| **Embench-IoT, all 19** | | | | **+0.5 %** | +0.7 % |
<!-- end -->

![Speed of five programs with a data cache of 16, 32 and 64 KiB](data_cache.png)

- **`xgboost`** walks through the same 400 trees for each of 128 samples, 30 KiB from the beginning to the end. In a cache of 16 KiB no line is still there when the next sample needs it. The program has
  20,447 misses with 16 KiB, 4,318 with 32 KiB and 110 with 64 KiB (event `DC_MISS`). What holds it back then are its branches, which depend on the data.
- `rsort` and `memcpy` fit into 32 KiB with their data. `spmv` needs 64 KiB.
- **`huffbench` is slower**, although it misses the cache less often. Its loads finish at other times, so the branch predictor learns in another order, and it predicts 60,323 branches wrong instead of 56,771.
- The other 26 programs change by less than 0.05 %. With 16 KiB all 31 need exactly the cycles that they needed before the size became an option.
- `membw` from the section above has arrays of 64 KiB and goes to the memory with every size. With 32 KiB its programs move up to 5 % more bytes per cycle, only `copy` moves 1 % less.
- **Clock and area** with 4 issues, from the same synthesis as [below](#clock-and-area): 621 MHz with both sizes, the best of four random starts, and 2,498 instead of 2,449 kGE of logic (+2.0 %). The memories
  of the cache are twice as large.
- The tables in the other sections were measured with 16 KiB.

## Embench-IoT

[Embench-IoT](https://github.com/embench/embench-iot) is a free collection of small real programs for embedded systems. It compares the time of each
program with that on a reference platform, an STM32F407 with a Cortex-M4 at 16 MHz. The score is the geometric mean of these ratios, and
for each MHz the Cortex-M4 has 1.00.

<!-- table embench -->
| Speed per MHz, Cortex-M4 = 1.00 | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| **GCC `-O2`** | **1.52** | **2.58** | **3.68** |
<!-- end -->

![Embench-IoT: speed of 19 programs with 1, 2 and 4 issues](embench.png)

<!-- table embench_prog -->
| Program | Instructions | IPC, 1 issue | 2 issues | 4 issues | Speed, 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|--:|--:|--:|--:|
| statemate | 1,625,080 | 0.98 | 1.45 | 1.57 | 3.86 | 5.72 | 6.22 |
| wikisort | 1,339,750 | 0.93 | 1.65 | 2.13 | 2.51 | 4.47 | 5.77 |
| md5sum | 2,319,547 | 0.99 | 1.95 | 3.33 | 1.68 | 3.31 | 5.64 |
| aha-mont64 | 2,133,487 | 0.98 | 1.80 | 2.98 | 1.83 | 3.39 | 5.59 |
| matmult-int | 2,711,639 | 0.99 | 1.97 | 3.74 | 1.47 | 2.92 | 5.53 |
| tarfind | 1,087,628 | 0.95 | 1.37 | 1.42 | 3.48 | 5.05 | 5.22 |
| depthconv | 3,035,461 | 1.00 | 1.98 | 3.90 | 1.26 | 2.50 | 4.93 |
| nettle-sha256 | 3,182,097 | 1.00 | 1.99 | 3.63 | 1.26 | 2.51 | 4.56 |
| picojpeg | 2,648,022 | 0.97 | 1.84 | 2.83 | 1.43 | 2.73 | 4.18 |
| nsichneu | 2,411,062 | 0.98 | 1.67 | 2.23 | 1.74 | 2.98 | 3.98 |
| ud | 2,715,025 | 0.98 | 1.82 | 2.73 | 1.42 | 2.63 | 3.96 |
| edn | 3,147,647 | 0.99 | 1.94 | 3.08 | 1.26 | 2.47 | 3.92 |
| nettle-aes | 3,792,898 | 1.00 | 1.97 | 3.44 | 1.04 | 2.05 | 3.59 |
| slre | 2,653,317 | 0.96 | 1.71 | 2.32 | 1.45 | 2.58 | 3.49 |
| huffbench | 2,079,319 | 0.78 | 1.17 | 1.56 | 1.50 | 2.26 | 3.00 |
| qrduino | 2,700,402 | 0.80 | 1.19 | 1.59 | 1.17 | 1.73 | 2.32 |
| sglib-combined | 2,410,220 | 0.74 | 1.02 | 1.29 | 1.27 | 1.75 | 2.22 |
| crc32 | 3,657,767 | 1.00 | 1.24 | 1.24 | 1.09 | 1.35 | 1.36 |
| xgboost | 3,323,007 | 0.66 | 0.90 | 1.06 | 0.70 | 0.96 | 1.13 |
<!-- end -->

- 2 issues are 70 % faster than one at the same clock, and 4 issues 43 % faster than two.
- Programs that calculate on arrays use the width best: `matmult-int`, `depthconv`, `nettle-sha256` and `nettle-aes` run 3.4 to 3.9 instructions per cycle
  with 4 issues.
- What holds the others back with 4 issues:
  * *Branches that are hard to predict:* `xgboost`, `huffbench`, `sglib-combined` and `qrduino` have 26 to 33 mispredicted branches per 1,000 instructions. `xgboost` also
    has more data than the D-cache holds.
  * *One store per cycle:* half of the instructions in `statemate` are stores.
  * *A chain through the memory:* `crc32` keeps its random number in a variable and reads it back in every round, so a round takes 17 cycles with 2 and with 4 issues. The
    way from the store to the load takes 11 of them.
- The [port for store addresses](#a-port-for-store-addresses) changes the average by 0.3 %. The single programs are between -1.8 and 3.9 % faster.

How it is measured:

* `make embench` builds the programs of version 2.0 and runs them in lockstep with Spike. `EMB_SETS="o2 o3 clang"` adds the two other sets of flags from
  [CoreMark](#coremark-with-clang).
* The flags are those of the reference, `-O2 -ffunction-sections -fdata-sections`, with GCC 15.2 and its newlib. `-march` is the same as for the other programs.
* Scale 1 of the suite is the work of about 4 million cycles of the Cortex-M4. As its rules say, everything runs once before the measurement to fill the caches,
  and each program checks its own results. The speed is the reference time in ms x 1000 / cycles.
* The branch predictor and the caches start with random contents here, as with every `make` run without `DEFS`, not with zeros as in the other sections. With zeros the score with 4 issues would be
  3.74 instead of 3.68: `sglib-combined`, `huffbench`, `aha-mont64`, `qrduino` and `ud` need 15.1, 7.1, 4.3, 3.4 and 2.8 % more cycles with random contents, the others change by 1.0 % at most. Everything runs once before the measurement, but
  the branch predictor still carries old entries then: its tagged tables give up a useful one only at every fourth search that finds no free place.
* The suite asks for runs of about four seconds. That would be 2.4 billion cycles for each program at 600 MHz, too many for a simulation, so these are not official scores.
* The geometric standard deviation with `-O2` is 1.48, 1.52 and 1.60 with 1, 2 and 4 issues.
* `EMB_VER=1.0` runs the older version, which has 4 floating-point programs instead of 4 of the integer ones. Its score is not given here: GCC 15 finds out that
  one loop of `nbody` calculates the same value 100 times and calls the function only once, so the program looks about a hundred times too fast.

## Clock and area

Synthesis of `lv_top` with `make synth` for the open Nangate 45 nm library, default sizes. This is an estimate to compare the
cores: typical corner, a fixed 3 fF of wire for each connection, no placement.

| | 1 issue | 2 issues | 4 issues | 2 issues, in order |
|---|--:|--:|--:|--:|
| Clock, MHz | 642 | 642 | 638 | 431 |
| Area without the memories, kGE | 1,101 | 1,538 | 2,365 | 1,486 |
| CoreMark, `-O2`, at this clock | 2,110 | 3,750 | 5,250 | 1,520 |

- The three widths reach nearly the same clock. With 1 and 2 issues the memory of the branch target buffer limits it: its data come 1.43 ns after the clock edge, and only
  one gate follows. With 4 issues two other paths of the front end are 1 % longer.
- The second issue brings 78 % more CoreMark for 40 % more area, and two more issues another 41 % for another 54 %.
- The sizing of the gates is a random search. With four different starting points the clock of one core differs by up to 2 %, and with earlier versions of the RTL by up to 4 %.
- `OOO=0` is for comparisons, not for a product: it keeps everything the out-of-order core needs, and finding the oldest instruction
  of all queues in one cycle has become its longest path.
- The table is from before the last additions: the [port for store addresses](#a-port-for-store-addresses), the 8 event counters and the 8 [miss registers](#miss-registers). With them the three cores
  have 1,159, 1,608 and 2,449 kGE and reach 642, 642 and 621 MHz.

### After the layout

All three widths have been laid out for 600 MHz up to the repair of all late paths, but not routed ([layout.md](layout.md)). The power is that of CoreMark with
`-O2` at 600 MHz: the activity comes from a simulation of the gates.

| | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| Clock, MHz | 612 | 620 | 608 |
| CoreMark, `-O2`, at this clock | 2,010 | 3,620 | 5,000 |
| Power at 600 MHz, mW | **642** | **895** | **1,408** |
| of it logic / clock tree / memories, mW | 364 / 214 / 65 | 532 / 273 / 89 | 839 / 417 / 152 |
| Die, mm² | 3.88 | 5.00 | 8.49 |
| Standard cells / memories, mm² | 0.91 / 2.07 | 1.27 / 2.53 | 1.97 / 3.79 |
| CoreMark per mW, at 600 MHz | 3.06 | 3.92 | 3.51 |
| CoreMark per mm² of the die, at the clock above | 518 | 724 | 589 |

- Typical corner, 1.1 V, 25 °C, wires estimated from the placement. Glitches are not counted, and the energy of the memories is estimated a little too high.
- 2 issues are the most efficient, by power and by area. 4 issues are the fastest: 41 % more CoreMark than 2 for 57 % more power and a die 70 % larger. 1 issue needs the
  least power and area, but gets less out of both.

## In order and out of order

<!-- table order -->
|  | 1 issue, in order | out of order | gain | 2 issues, in order | out of order | gain | 4 issues, in order | out of order | gain |
|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| CoreMark/MHz, `-O2` | 2.68 | 3.28 | +22 % | 3.53 | 5.84 | +66 % | 3.90 | 8.23 | +111 % |
| CoreMark/MHz, `-O3` and unrolling | 2.93 | 3.47 | +18 % | 3.91 | 6.07 | +55 % | 4.42 | 8.46 | +91 % |
| Dhrystone, DMIPS/MHz | 1.75 | 1.96 | +12 % | 2.47 | 3.55 | +44 % | 2.81 | 5.05 | +80 % |
| Speed over all 12 programs, 2 issues out of order = 1.00 | 0.58 | 0.62 | +6 % | 0.77 | 1.00 | +30 % | 0.86 | 1.27 | +48 % |
<!-- end -->

Each program on its own, instructions per cycle:

<!-- table order_prog -->
| Program | IPC, 1 issue in order | out of order | gain | IPC, 2 issues in order | out of order | gain | IPC, 4 issues in order | out of order | gain |
|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| coremark -O2 | 0.80 | 0.98 | +22 % | 1.05 | 1.74 | +66 % | 1.16 | 2.45 | +111 % |
| coremark -O3 | 0.82 | 0.98 | +18 % | 1.10 | 1.71 | +55 % | 1.24 | 2.38 | +91 % |
| dhrystone | 0.89 | 0.99 | +12 % | 1.25 | 1.80 | +44 % | 1.43 | 2.56 | +80 % |
| median | 0.71 | 0.74 | +5 % | 0.97 | 1.07 | +10 % | 1.15 | 1.43 | +25 % |
| multiply | 1.00 | 1.00 | +0 % | 1.71 | 1.99 | +17 % | 2.32 | 3.44 | +48 % |
| qsort | 0.50 | 0.54 | +8 % | 0.57 | 0.67 | +16 % | 0.63 | 0.74 | +16 % |
| rsort | 0.90 | 0.94 | +5 % | 1.12 | 1.68 | +49 % | 1.27 | 1.94 | +53 % |
| towers | 0.86 | 0.89 | +3 % | 1.09 | 1.28 | +17 % | 1.14 | 1.19 | +4 % |
| vvadd | 0.97 | 0.99 | +2 % | 1.54 | 1.96 | +28 % | 1.90 | 3.77 | +98 % |
| memcpy | 0.44 | 0.40 | -7 % | 0.48 | 0.49 | +1 % | 0.48 | 0.48 | +1 % |
| mm | 0.99 | 1.00 | +0 % | 1.23 | 1.52 | +23 % | 1.28 | 1.55 | +21 % |
| spmv | 0.73 | 0.82 | +13 % | 0.87 | 1.38 | +58 % | 0.94 | 1.67 | +77 % |
<!-- end -->

Both cores are built from the same source and differ only in the order of issue (`OOO=0` or `1`). Caches, branch prediction,
pipeline length, renaming and loads that do not block are the same. The tables therefore show what the free order of issue is
worth, not how a core designed for in-order issue would compare: that one could leave out the renaming and might need fewer
pipeline stages. For its clock and area see [above](#clock-and-area).

- The wider the core, the more the order matters: CoreMark gains 22 % at 1 issue, 66 % at 2 and 111 % at 4 (`-O2`).
- In order, more issues hardly pay: from 2 to 4 issues CoreMark `-O2` gains 11 %, out of order 41 %.
- CoreMark gains more than most programs. The geometric mean over the 12 programs is 6 %, 30 % and 48 %.
- `memcpy` and `towers` gain at most 5 % at 4 issues. At 1 issue `memcpy` is 7 % slower out of order than in order.

CoreMark/MHz with `-O2` / `-O3` for different sizes of the reorder buffer (bold: default):

<!-- table rob_order -->
| Entries | 1 issue, in order | out of order | 2 issues, in order | out of order | 4 issues, in order | out of order |
|---|--:|--:|--:|--:|--:|--:|
| 8 | 2.58 / 2.79 | 2.81 / 2.95 | 2.83 / 3.06 | 2.97 / 3.11 | 2.87 / 3.10 | 2.99 / 3.15 |
| 16 | 2.68 / 2.93 | 3.27 / 3.45 | 3.49 / 3.82 | 4.52 / 4.75 | 3.79 / 4.20 | 4.73 / 5.04 |
| 32 | **2.68 / 2.93** | **3.28 / 3.47** | 3.51 / 3.85 | 5.63 / 5.85 | 3.90 / 4.42 | 6.54 / 6.90 |
| 64 | 2.68 / 2.93 | 3.28 / 3.47 | **3.53 / 3.91** | **5.84 / 6.07** | 3.89 / 4.43 | 7.99 / 8.22 |
| 128 | 2.68 / 2.93 | 3.28 / 3.47 | 3.52 / 3.91 | 5.84 / 6.07 | **3.90 / 4.42** | **8.23 / 8.46** |
| 256 | 2.68 / 2.93 | 3.28 / 3.47 | 3.52 / 3.91 | 5.84 / 6.07 | 3.90 / 4.42 | 8.23 / 8.46 |
<!-- end -->

- The defaults (32, 64 and 128 entries for 1, 2 and 4 issues) are large enough: twice the size changes nothing.
- Half of the default costs less than 1 % at 1 issue, 4 % at 2 and 3 % at 4 issues.
- In order, 16 entries are enough at 1 issue, and 32 at 4 issues; at 2 issues 64 entries still add up to 2 % over 32.
- A small buffer takes away most of what the free order of issue is worth: with 8 entries it gains only 9 %, 5 % and
  4 % at 1, 2 and 4 issues (`-O2`), and four issues are hardly faster than two.

## With and without BTB and store buffer

CoreMark/MHz with `-O2`, all other sizes as usual. In brackets: change against the core with both.

<!-- table onoff_o2 -->
|  | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| BTB and store buffer | 3.28 | 5.84 | 8.23 |
| no BTB | 1.56 (-53 %) | 1.84 (-68 %) | 2.02 (-75 %) |
| no store buffer | 3.23 (-1 %) | 4.75 (-19 %) | 5.54 (-33 %) |
| neither | 1.56 (-53 %) | 1.84 (-68 %) | 2.02 (-75 %) |
<!-- end -->

The same with `-O3` and unrolling:

<!-- table onoff_o3 -->
|  | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| BTB and store buffer | 3.47 | 6.07 | 8.46 |
| no BTB | 1.68 (-51 %) | 2.00 (-67 %) | 2.20 (-74 %) |
| no store buffer | 3.12 (-10 %) | 4.39 (-28 %) | 5.46 (-35 %) |
| neither | 1.68 (-52 %) | 1.98 (-67 %) | 2.17 (-74 %) |
<!-- end -->

The BTB decides whether a wide core is worth its area. Without it the `-O2` program has 100 to 123 mispredictions for every
1000 instructions instead of 2.4, and 69 to 106 more fetches are corrected by the decoder. The core then waits for the next
instructions most of the time: four issues are only 30 % faster than one, against 151 % with a BTB.

The store buffer matters more the wider the core is. Without it a store holds its store queue entry until the stores
before it are in the cache. The queue fills up and instructions have to wait at dispatch: at 2 issues in 177 instead of
43 cycles for every 1000 instructions, at 4 issues in 331 instead of 119 cycles. `-O3` suffers more than
`-O2` and is then the slower of the two at every width.

Without a BTB the store buffer changes the result by about 1 % at most. The core fetches so slowly that stores have time to leave
one after the other.

## Branch target buffer

CoreMark/MHz, `-O2` / `-O3`:

<!-- table btb_score -->
| Entries | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| 0 | 1.56 / 1.68 | 1.84 / 2.00 | 2.02 / 2.20 |
| 128 | 3.26 / 3.43 | 5.75 / 5.99 | 8.12 / 8.22 |
| 256 | 3.28 / 3.46 | 5.79 / 6.04 | 8.20 / 8.34 |
| 512 | 3.28 / 3.46 | 5.84 / 6.07 | 8.26 / 8.41 |
| 1024 | **3.28 / 3.47** | **5.84 / 6.07** | 8.24 / 8.45 |
| 2048 | 3.28 / 3.47 | 5.84 / 6.07 | **8.23 / 8.46** |
| 4096 | 3.28 / 3.47 | 5.84 / 6.08 | 8.23 / 8.47 |
<!-- end -->

Speed over all 12 programs:

<!-- table btb_speed -->
| Entries | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| 0 | 0.635 | 0.504 | 0.445 |
| 128 | 0.981 | 0.971 | 0.952 |
| 256 | 0.997 | 0.998 | 0.994 |
| 512 | 0.997 | 0.999 | 0.988 |
| 1024 | **1.000** | **1.000** | 0.997 |
| 2048 | 1.002 | 1.001 | **1.000** |
| 4096 | 0.999 | 0.996 | 0.997 |
<!-- end -->

These programs have few branches. `sw/bench/capacity.c` shows the limit itself: loops through 128 to 4096
taken branches, in cycles per branch.

2 issues:

<!-- table btb_cap2 -->
| Entries | 128 branches | 256 branches | 512 branches | 1024 branches | 2048 branches | 4096 branches |
|---|--:|--:|--:|--:|--:|--:|
| 0 | 10.1 | 10.0 | 10.0 | 10.0 | 10.0 | 10.1 |
| 128 | 1.7 | 8.4 | 9.9 | 10.0 | 10.0 | 10.0 |
| 256 | 1.6 | 2.1 | 8.6 | 10.0 | 10.0 | 10.0 |
| 512 | 1.7 | 2.1 | 2.0 | 8.5 | 10.0 | 10.0 |
| **1024** | 1.7 | 2.0 | 2.0 | 2.0 | 8.6 | 10.0 |
| 2048 | 1.7 | 2.0 | 2.0 | 2.0 | 2.0 | 8.5 |
| 4096 | 1.8 | 2.0 | 2.0 | 2.0 | 2.0 | 2.3 |
<!-- end -->

4 issues:

<!-- table btb_cap4 -->
| Entries | 128 branches | 256 branches | 512 branches | 1024 branches | 2048 branches | 4096 branches |
|---|--:|--:|--:|--:|--:|--:|
| 0 | 10.1 | 10.0 | 10.0 | 10.0 | 10.0 | 10.1 |
| 128 | 1.7 | 8.5 | 9.9 | 10.0 | 10.0 | 10.1 |
| 256 | 1.7 | 2.1 | 8.7 | 10.0 | 10.0 | 10.1 |
| 512 | 1.7 | 2.0 | 2.0 | 8.6 | 10.0 | 10.1 |
| 1024 | 1.7 | 2.0 | 2.0 | 2.0 | 8.5 | 10.0 |
| **2048** | 1.7 | 2.0 | 2.0 | 2.0 | 2.0 | 8.6 |
| 4096 | 1.7 | 2.0 | 2.0 | 2.0 | 2.0 | 2.3 |
<!-- end -->

- 256 entries are enough for these programs: all 12 together are within 1 % of the default. With 128 entries they lose 2 to 5 %.
- The larger defaults are for programs with more branches. A taken branch costs 2 cycles while all of them fit into the BTB, and
  10 cycles without a hit. The change is abrupt, because a loop that is too long replaces most entries before they are used again. The way of a new
  entry is partly random, so a loop with twice as many branches as entries still finds some of them: 8.5 cycles.

## Store queue

CoreMark/MHz, `-O2` / `-O3`:

<!-- table sq_score -->
| Entries | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| 4 | 3.28 / 3.46 | 5.73 / 5.81 | – |
| 8 | 3.28 / 3.47 | 5.84 / 6.04 | 8.22 / 8.36 |
| 16 | **3.28 / 3.47** | **5.84 / 6.07** | **8.23 / 8.46** |
| 32 | 3.28 / 3.47 | 5.83 / 6.08 | 8.24 / 8.48 |
<!-- end -->

Speed over all 12 programs:

<!-- table sq_speed -->
| Entries | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| 4 | 0.944 | 0.866 | – |
| 8 | 0.992 | 0.952 | 0.940 |
| 16 | **1.000** | **1.000** | **1.000** |
| 32 | 1.000 | 0.997 | 1.004 |
<!-- end -->

Bursts of 4 to 64 stores that all miss the D-cache, each followed by eight other instructions. Cycles per store until
the last one has committed, 2 issues:

<!-- table sq_cap2 -->
| Entries | 4 stores | 8 stores | 16 stores | 32 stores | 64 stores |
|---|--:|--:|--:|--:|--:|
| 4 | 8.5 | 7.3 | 13.0 | 17.9 | 20.3 |
| 8 | 8.5 | 7.0 | 6.7 | 15.2 | 18.9 |
| **16** | 8.5 | 7.0 | 6.6 | 9.4 | 16.0 |
| 32 | 8.5 | 7.0 | 6.6 | 7.3 | 10.2 |
<!-- end -->

4 issues:

<!-- table sq_cap4 -->
| Entries | 4 stores | 8 stores | 16 stores | 32 stores | 64 stores |
|---|--:|--:|--:|--:|--:|
| 8 | 5.0 | 3.9 | 5.2 | 15.4 | 18.8 |
| **16** | 5.0 | 3.9 | 4.3 | 9.3 | 15.9 |
| 32 | 5.0 | 3.9 | 4.3 | 6.1 | 10.1 |
<!-- end -->

- 8 entries lose 5 to 6 % over all programs at 2 and 4 issues, 4 entries 13 % at 2 issues. With 1 issue 8 entries lose less than 1 %.
- 32 entries change the mean by less than 1 %. Dhrystone is the exception: 3.55 to 3.84 DMIPS/MHz at 2 issues and 5.05 to 5.71 at 4.
- Long bursts of stores that miss the cache profit as well: 64 stores take 10 instead of 16 cycles each.

## Store buffer

CoreMark/MHz, `-O2` / `-O3`:

<!-- table sb_score -->
| Entries | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| 0 | 3.23 / 3.12 | 4.75 / 4.39 | 5.54 / 5.46 |
| 2 | 3.28 / 3.47 | 5.67 / 5.90 | 7.95 / 8.04 |
| 4 | 3.28 / 3.47 | 5.83 / 6.05 | 8.24 / 8.48 |
| 8 | **3.28 / 3.47** | **5.84 / 6.07** | **8.23 / 8.46** |
| 16 | 3.28 / 3.47 | 5.84 / 6.07 | 8.24 / 8.45 |
<!-- end -->

Speed over all 12 programs:

<!-- table sb_speed -->
| Entries | 1 issue | 2 issues | 4 issues |
|---|--:|--:|--:|
| 0 | 0.747 | 0.588 | 0.512 |
| 2 | 0.970 | 0.880 | 0.843 |
| 4 | 0.999 | 0.973 | 0.973 |
| 8 | **1.000** | **1.000** | **1.000** |
| 16 | 1.006 | 0.997 | 0.994 |
<!-- end -->

The same bursts of stores, 2 issues:

<!-- table sb_cap2 -->
| Entries | 4 stores | 8 stores | 16 stores | 32 stores | 64 stores |
|---|--:|--:|--:|--:|--:|
| 0 | 8.5 | 7.0 | 6.6 | 19.3 | 23.7 |
| 2 | 8.5 | 7.0 | 6.6 | 16.7 | 24.3 |
| 4 | 8.5 | 7.0 | 6.6 | 13.1 | 19.1 |
| **8** | 8.5 | 7.0 | 6.6 | 9.4 | 16.0 |
| 16 | 8.5 | 7.0 | 6.6 | 7.3 | 12.8 |
<!-- end -->

4 issues:

<!-- table sb_cap4 -->
| Entries | 4 stores | 8 stores | 16 stores | 32 stores | 64 stores |
|---|--:|--:|--:|--:|--:|
| 0 | 5.0 | 3.9 | 4.2 | 19.2 | 23.6 |
| 2 | 5.0 | 3.9 | 4.2 | 16.5 | 24.2 |
| 4 | 5.0 | 3.9 | 4.2 | 13.2 | 19.0 |
| **8** | 5.0 | 3.9 | 4.3 | 9.3 | 15.9 |
| 16 | 5.0 | 3.9 | 4.2 | 6.1 | 12.9 |
<!-- end -->

- 4 entries lose 3 % over all programs at 2 and 4 issues, 2 entries 12 and 16 %. With 1 issue 4 entries are enough.
- 16 entries bring nothing for the programs. They only help bursts of 32 and more stores that miss the cache.

## DDR5 memory

`DDR5=` puts a DDR5 memory with its controller behind the AXI port instead of the fixed delay, for every target that runs programs:

```
make bench DDR5=4800B                         # the defaults, with the controller of Ramulator 2
make bench DDR5=5600B,clk=1000,ch=1           # more parameters after commas
make bench DDR5=4800B,model=own               # the controller of sim/ddr5.h, see below
make ddr5-test                                # the model against the rules of the standard
make ramulator-test                           # both models against each other
```

![Performance matrix with DDR5 memory](performance_ddr5.png)

`DDR5=` uses the controller of Ramulator 2. The tables in this section, unless marked Ramulator, were measured with `model=own`, the controller in `sim/ddr5.h`.
That model gives the commands ACT, RD, WR, PRE and REF with the spacing that the standard demands, and answers when the data
would be there. A faster core clock makes the same memory slower in cycles. The default core with 2 issues and DDR5-4800B:

<!-- table ddr5_mem -->
|  | fixed, 60 cycles | DDR5, 600 MHz | DDR5, 1 GHz | DDR5, 2 GHz | DDR5, 3 GHz |
|---|--:|--:|--:|--:|--:|
| Load to use, memory, cycles | 74 | 50 | 72 | 126 | 180 |
| Reading, bytes per cycle | 3.16 | 4.04 | 3.42 | 2.04 | 1.46 |
| Writing, bytes per cycle | 1.72 | 2.21 | 1.95 | 1.19 | 0.85 |
| `memcpy`, bytes per cycle | 1.20 | 1.32 | 1.00 | 0.61 | 0.43 |
<!-- end -->

<!-- table ddr5_speed -->
|  | fixed, 60 cycles | DDR5, 600 MHz | DDR5, 1 GHz | DDR5, 2 GHz | DDR5, 3 GHz |
|---|--:|--:|--:|--:|--:|
| CoreMark/MHz `-O2`, 1 issue | 3.28 | 3.28 | 3.28 | 3.28 | 3.27 |
| CoreMark/MHz `-O2`, 2 issues | 5.84 | 5.84 | 5.84 | 5.81 | 5.81 |
| CoreMark/MHz `-O2`, 4 issues | 8.23 | 8.25 | 8.26 | 8.20 | 8.22 |
| Speed over all 12 programs, 1 issue | 1.000 | 1.025 | 1.002 | 0.955 | 0.924 |
| Speed over all 12 programs, 2 issues | 1.000 | 1.018 | 0.988 | 0.935 | 0.880 |
| Speed over all 12 programs, 4 issues | 1.000 | 1.016 | 0.987 | 0.913 | 0.863 |
<!-- end -->

Speed is the geometric mean over 12 programs, for each cycle, against the fixed delay. Instructions per cycle:

<!-- table ddr5_prog -->
| Program, 2 issues | fixed, 60 cycles | DDR5, 600 MHz | DDR5, 1 GHz | DDR5, 2 GHz | DDR5, 3 GHz |
|---|--:|--:|--:|--:|--:|
| coremark -O2 | 1.74 | 1.74 | 1.74 | 1.73 | 1.73 |
| coremark -O3 | 1.71 | 1.71 | 1.71 | 1.70 | 1.70 |
| dhrystone | 1.80 | 1.80 | 1.80 | 1.80 | 1.79 |
| median | 1.07 | 1.06 | 1.05 | 1.11 | 1.09 |
| multiply | 1.99 | 1.99 | 1.99 | 1.98 | 1.98 |
| qsort | 0.67 | 0.66 | 0.67 | 0.66 | 0.67 |
| rsort | 1.68 | 1.74 | 1.65 | 1.47 | 1.29 |
| towers | 1.28 | 1.24 | 1.24 | 1.28 | 1.25 |
| vvadd | 1.96 | 1.96 | 1.96 | 1.96 | 1.97 |
| memcpy | 0.49 | 0.58 | 0.45 | 0.30 | 0.22 |
| mm | 1.52 | 1.52 | 1.52 | 1.52 | 1.52 |
| spmv | 1.38 | 1.42 | 1.35 | 1.12 | 0.86 |
<!-- end -->

* At 600 MHz the fixed delay of 60 cycles is longer than that of a DDR5 memory. It fits a core clock of about 1 GHz.
* **Dhrystone hardly depends on the memory timing any more.** With an earlier replacement rule of the BTB some timings made it 25 % slower with 4 issues,
  depending on how the first cycles went, and with 1 issue it was always 6 % slower than now. With the present rule 13 other memory timings give 56,171 to 56,662 cycles
  with 4 issues. The rule is described in [architecture.md](architecture.md).
* CoreMark stays in the caches and shows nothing of the memory. `memcpy`, `spmv` and `rsort` do.
* Clocks above 600 MHz are not reachable with the 45 nm library of the synthesis. They show what a faster process would bring.

| Parameter | Default | Meaning |
|---|---|---|
| first value | `4800B` | 3200, 4800, 5600 or 6400 MT/s with speed bin A, B or C |
| `clk` | 600 | clock of the core, MHz |
| `ch`, `ranks` | 2, 1 | channels of 32 bits: 1 to 16; ranks: 1, 2, 4 |
| `gb`, `width` | 16, 8 | Gbit of a device: 8, 16, 24, 32; its data pins: 8 or 16 |
| `cl`, `rcd`, `rp` | of the speed | latencies in clocks of the memory |
| `page` | `open` | `closed`: a page closes when no waiting request needs it |
| `map` | `bg` | address map: `bg` neighbouring lines in other bank groups, `row` a page in one piece, `bank` neighbouring lines in other banks |
| `hash`, `chhash` | 1, 0 | bank, channel also from the upper address bits |
| `refresh` | `on` | `off` for tests |
| `rq`, `wq`, `whi`, `wlo` | 32, 32, 24, 8 | queues of a channel; writes start at `whi` and stop at `wlo` when reads wait |
| `front`, `back` | 10, 15 | ns for a request to the memory and for the data back: controller, PHY and bus |
| `idle`, `starve` | 50, 500 | ns without reads until writes start; ns after which a read is not overtaken any more in its bank |
| `model` | `ramulator` | `own`: the controller of `sim/ddr5.h`. Ramulator has no `cl`, `rcd`, `rp`, `idle` or `starve` |

`front`, `back`, `idle` and `starve` are assumptions, not published values. The timing values are those of
[Ramulator 2.1](https://github.com/CMU-SAFARI/ramulator2/blob/main/python/ramulator/dram/ddr5.py), compared with
[gem5](https://github.com/gem5/gem5/blob/stable/src/python/gem5/components/memory/dram_interfaces/ddr5.py); the standard itself was not at hand.
Not modelled: refresh of single banks, postponed refreshes, refresh management, power-down, CRC and error correction.

### Ramulator 2 as the memory

Ramulator 2 ([`sim/ramulator.cpp`](../sim/ramulator.cpp)) is the default DDR5 controller, one for each channel. `model=own` selects the controller of `sim/ddr5.h`.
Devices, address map, queue sizes, `front` and `back` stay the same, so a difference comes from the controller.

<!-- table ddr5_ram -->
| 2 issues | 600 MHz, `ddr5.h` | 600 MHz, Ramulator | 2 GHz, `ddr5.h` | 2 GHz, Ramulator |
|---|--:|--:|--:|--:|
| Load to use, memory, cycles | 49.5 | 49.5 | 125.6 | 125.9 |
| Reading, bytes per cycle | 4.04 | 4.06 | 2.04 | 2.05 |
| Writing, bytes per cycle | 2.21 | 2.20 | 1.19 | 1.37 |
| `memcpy`, bytes per cycle | 1.32 | 1.31 | 0.61 | 0.58 |
| CoreMark/MHz `-O2` | 5.84 | 5.84 | 5.81 | 5.81 |
| Speed over all 12 programs | 1.018 | 1.018 | 0.935 | 0.937 |
| `rsort`, instructions per cycle | 1.74 | 1.74 | 1.47 | 1.47 |
| `memcpy`, instructions per cycle | 0.58 | 0.58 | 0.30 | 0.30 |
| `spmv`, instructions per cycle | 1.42 | 1.43 | 1.12 | 1.15 |
<!-- end -->

The programs hardly see which controller is behind the port: 9 of 12 take the same number of cycles within 0.1 % at both clocks, and none differs by more than
2.4 % (`spmv` at 2 GHz). Only long streams of writes do: 15 % faster with Ramulator at 2 GHz, and `memcpy` of 512 KiB 5 % slower.

`make ramulator-test` lets both check each other:

* All 2592 timing values of 96 combinations of speed and device are equal. This is no independent proof of the values: both have them from the same table.
* 228 setups with random traffic: Ramulator's 3.6 million commands keep the rules written down in `sim/ddr5_check.h`, and the 3.3 million commands of
  `sim/ddr5.h` are all allowed by the DRAM of Ramulator. It also finds each of 15 models with one value too short by one clock.
* A single read takes the same time in both: 88 clocks of the memory with a closed bank, 49 with an open row, 126 with another row open.
* Streams differ by less than 1 %. With two ranks Ramulator reads 3 % faster, because it refreshes both ranks at the same time and `ddr5.h` one after the other.
* Random lines run 1 to 14 % faster with Ramulator. It starts to write as soon as no read waits (`idle=0` here) and finishes accesses to
  rows that are open already after it has changed between reading and writing.

The first comparison found three errors in `sim/ddr5.h`, which are corrected: the standard counts from the second cycle of ACT, RD and WR, so data came one
clock (0.4 ns) too early; with `page=closed` a refresh could close the banks before a write had been stored, and a read that closes its row could follow a write too soon.

## Pictures in tiles

A picture can lie in memory row after row, or in tiles, so that pixels above each other are close in memory too. The tile here has
256 bytes x 8 rows (64 x 8 pixels), the format of the vector graphics core vg.dev. `make ddr5-tile` sends the traffic of six kinds of picture work
to the memory model, without a core. `make tile DDR5=...` runs `sw/bench/tile.c` on the core with both layouts;
the results below are from the core with 2 issues (`ISSUE=2`).

![Tiles against rows](tiled_memory.png)

Speed against rows with interleaved bank groups, geometric means:

| | Memory alone, 32 reads open | 4 reads open | Tessara-RV64, 600 MHz | Tessara-RV64, 2 GHz |
|---|---|---|---|---|
| Rows, `map=bg` | 1.00 | 1.00 | 1.00 | 1.00 |
| Tiles, `map=bg` | 1.00 | 0.93 | 0.95 | 1.00 |
| Rows, `map=row` | 0.92 | 0.84 | 0.95 | 0.92 |
| Tiles, `map=row` | 0.88 | 0.98 | 0.98 | 1.07 |

* **The address map decides whether tiles help.** With `map=bg` 64 KB of addresses share the open pages, which are 8 rows of a picture with 1920 pixels in
  a row already. A tile of 8 rows has nothing to add and finds fewer pages open. With `map=row` a page is one piece of 8 KB: tiles raise the hits
  from 6 to 87 % when a picture is read in columns.
* **More hits are not more bandwidth.** With `map=row` a tile keeps its accesses in one bank group, where DDR5 needs a longer distance between them.
  Filling rectangles gets 23 % slower. With 32 reads open the controller hides most closed pages anyway.
* **Few open reads profit most.** The data cache had 4 misses open in these measurements (now 8, see [miss registers](#miss-registers)), so the latency of each counts.
* **Steps of an even number of lines use only one of two channels**, because the lowest address bit above the line selects it. Reading columns stops at
  17.7 GB/s in both layouts. `chhash=1` brings 23.3 GB/s with rows and 24.0 GB/s with tiles.
* **Software pays for the address.** Turning a picture by 30 degrees calculates an address for each pixel: 55 % more instructions with tiles and
  26 to 33 % less speed. Hardware does not have this cost.
* Reading in blocks of 64 x 8 pixels is 1.2 to 1.7 times as fast with tiles, also with the fixed delay: the addresses then follow each other, as the
  prefetcher of the data cache expects.

## Limits

* **Clock and area are not part of the results per MHz.** The cores under [Clock and area](#clock-and-area) are estimates from the synthesis
  and from layouts that have not been routed. Other sizes of the BTB, the queues and the reorder buffer have not been synthesized.
* **The programs are small.** Code and data mostly fit into the caches, and there is no operating system. Larger programs have more
  branches and more misses, so they need a larger BTB and wait longer for the memory.
* **All tables but those under [DDR5 memory](#ddr5-memory) and [Pictures in tiles](#pictures-in-tiles) use a simple memory** with a fixed delay of 60 cycles.
  A faster clock makes a real memory slower in cycles.
* **Small differences mean nothing.** The kernels are short, and a size also changes when things happen. The mean over all programs
  moves by about 1 % between sizes that are all large enough, Dhrystone alone by up to 3 %.
* **One structure was changed at a time.** Small sizes together can lose more, or less, than the sum.

## Repeat the measurement

```
python3 sim/bench_matrix.py list                    # the configurations
BUILDS=2 JOBS=4 python3 sim/bench_matrix.py run     # build and measure all of them
python3 sim/bench_matrix.py run i4_b2048_q16_s8     # only one
JOBS=4 python3 sim/bench_matrix.py ddr5             # the default cores with DDR5 memory
JOBS=4 python3 sim/bench_matrix.py ramulator        # 2 issues with the memory controller of Ramulator 2
python3 sim/bench_matrix.py doc                     # write the tables of this file
make embench ISSUE=2                                # Embench-IoT; its tables are not written by the script
```

`run` skips what is newer than its simulator and its programs. Results and logs are in `build/matrix`. The
CoreMark and Embench-IoT sources and riscv-tests have to be in `build/dl`, see the [README](../README.md).
