# Tessara-RV64: a 64-bit four-issue out-of-order RISC-V core

A RV64GC core in SystemVerilog, simulated with Verilator. It boots Linux 6.12 to a shell.

* RV64GC with the mandatory extensions of the [profile RVB23](docs/architecture.md#profile-rvb23), one of them with a condition, and Zfhmin; M/S/U mode; Sv39 MMU; physical memory protection with 16 entries
* Four instructions renamed and committed per cycle, up to eight issued; 128-entry reorder buffer. `ISSUE=2` and `ISSUE=1` build smaller cores, see
  [Choosing a core](#choosing-a-core-power-performance-and-area)
* Two loads and a store per cycle
* 32 KiB I-cache, 32 KiB D-cache with prefetcher (16 KiB with 1 and 2 issues; `DC=16`, `32` or `64`), BTB, TAGE branch predictor, instruction buffer, write buffer, two TLB levels
* Up to 11 reads open on the bus at the same time: 8 lines for the D-cache, 2 for the I-cache and an access that is not cached; and 4 lines on their way back
* [Performance counters](docs/performance-counters.md): 8 counters for 105 events, with filters for each privilege mode. They show for every cycle why a slot of the core stayed empty
* All memories are SRAM ports on the top level
* Floating-point interface with a separate latency for each operation class, single and double precision; half precision is loaded, stored and converted
* One AXI4 master, 128 bits
* Pointers with tags: each mode can have the upper 7 or 16 bits of its data addresses ignored (pointer masking: Smmpm, Smnpm, Ssnpm)
* JTAG port with a RISC-V debug module: halt, single step, software breakpoints, all registers, memory through the program buffer

| Document | Content |
|----------|---------|
| [docs/architecture.md](docs/architecture.md) | pipeline, structures, mechanisms, limits |
| [docs/debug-guide.md](docs/debug-guide.md) | RTL waveform capture, Surfer and Konata correlation, and the Surfer and GTKWave signal lists |
| [docs/interfaces.md](docs/interfaces.md) | use in a system on a chip, options, SRAM ports, floating-point interface, AXI, other ports |
| [docs/datasheet.adoc](docs/datasheet.adoc) | ISA, microarchitecture, RTL parameters, interfaces, benchmarks, SoC integration, ASIC and FPGA reference flows |
| [English product brief](docs/Tessara-RV64_Product_Brief_EN.adoc) | product overview and implementation results |
| [docs/benchmarks.md](docs/benchmarks.md) | performance for 1, 2 and 4 issues, in order and out of order, for all sizes; clock and area |
| [docs/performance-counters.md](docs/performance-counters.md) | the events, how to find out what limits a program, use in M mode and with Linux perf |
| [docs/layout.md](docs/layout.md) | placement, routing and rule check in 45 nm |
| [docs/fpga.md](docs/fpga.md) | a system with DDR4, UART and JTAG on an XCKU5P board, for 1 and 2 issues, and 4 as a trial |

## Results

The default core with 4 issues, simulated with 60 cycles from a read request to the first data beat. The other widths are in the next section.

| Program | Instructions per cycle | Note |
|---------|------------------------|------|
| CoreMark, `-O2` | 2.53 | 8.49 CoreMark/MHz |
| CoreMark, tuned `-O3` | 2.45 | 8.71 CoreMark/MHz, flags in `sw/coremark.mk` |
| CoreMark, built by Clang 23 | 2.35 | 10.53 CoreMark/MHz with only 10 iterations; 21 % fewer instructions, see [docs/benchmarks.md](docs/benchmarks.md#coremark-with-clang) |
| Dhrystone | 2.57 | 5.06 DMIPS/MHz, see below |
| Embench-IoT 2.0, `-O2` | 2.09 | 3.68 times a Cortex-M4 at the same clock: geometric mean of 19 programs, see [docs/benchmarks.md](docs/benchmarks.md#embench-iot) |
| rsort, multiply, vvadd | 2.01, 3.45, 3.86 | |
| mm (double-precision matrix multiply) | 1.55 | 1.82 flops per cycle |
| qsort, median | 0.74, 1.40 | limited by unpredictable branches |
| Linux boot and self test | 0.86 | 103.1 million instructions, 120 million cycles; limited by cache misses and branches |

CoreMark is the 2K performance run, with GCC 15.2 and 100 iterations if the table does not say otherwise; all check values are
correct. It is not an official score: the rules ask for a run of at least 10 seconds, which
would take hours in simulation. 10 iterations, as in [docs/benchmarks.md](docs/benchmarks.md), give up
to 2 % less, because the branch predictor is still learning.

All memories start with zeros here, as in [docs/benchmarks.md](docs/benchmarks.md). `make coremark` and `make bench` start the branch predictor with random
contents instead. That changes CoreMark by less than 0.5 % with GCC, by about 1 % with Clang and 10 iterations, and the
shortest programs by up to 10 %.

The lines before the last one were measured with 4 miss registers in the D-cache. The 8 that it has now change CoreMark and Dhrystone by less than 0.1 % and Embench-IoT by 0.3 %. Copies of memory
are 41 % faster, and the short `median` is 5 % slower because a few more branches are predicted wrong, see [docs/benchmarks.md](docs/benchmarks.md#miss-registers).

Dhrystone uses the `strcmp` and `strcpy` in `sw/bench/rt.c`, which are written with the
Zbb instruction `orc.b`. Do not compare the number with results from a plain C library.

## Choosing a core: power, performance and area

One source builds three cores: `ISSUE=1`, `2` or `4` sets how many instructions the core renames and commits per cycle. The default is 4, the fastest one
(2 for the system in `fpga/`, where 4 issues fit only with smaller queues).

* **4 issues** (default): the most speed from one program.
* **2 issues:** the most work per watt and per mm², the best choice when power or area count as much as speed.
* **1 issue:** the smallest die, for control tasks and simple devices.

| | 1 issue | 2 issues | 4 issues, default |
|---|--:|--:|--:|
| Clock after the layout, MHz | **612** | **620** | **608** |
| CoreMark/MHz, `-O2` | 3.28 | 5.84 | 8.23 |
| CoreMark at this clock | **2,010** | **3,620** | **5,000** |
| Embench-IoT 2.0 per MHz, Cortex-M4 = 1.00 | 1.52 | 2.58 | 3.68 |
| Speed over 12 programs at the same clock, 2 issues = 1.00 | 0.62 | 1.00 | 1.27 |
| Linux boot and self test, instructions per cycle | 0.56 | 0.73 | 0.83 |
| Power with CoreMark at 600 MHz, mW | **642** | **895** | **1,408** |
| of it logic / clock tree / memories, mW | 364 / 214 / 65 | 532 / 273 / 89 | 839 / 417 / 152 |
| Die, mm² | **3.88** | **5.00** | **8.49** |
| of it standard cells / memories, mm² | 0.91 / 2.07 | 1.27 / 2.53 | 1.97 / 3.79 |
| CoreMark per mW at 600 MHz, more is better | 3.06 | 3.92 | 3.51 |
| CoreMark per mm² of the die, more is better | 518 | 724 | 589 |
| Energy for one CoreMark iteration at 600 MHz, µJ, less is better | 326 | 255 | 285 |

The layouts are from before the core with 4 issues got a [port of its own for store addresses](docs/benchmarks.md#a-port-for-store-addresses). With the port it does 1.5 % more
per cycle, has 1.6 % more logic, and reaches the same clock in the synthesis.

### What the numbers say

* **Performance.** All three cores reach about the same clock, so the width decides the speed. The second issue brings 80 % more CoreMark, the step from 2 to 4 issues
  another 38 %. CoreMark computes in its caches and likes a wide core. Programs that wait for memory or for hard branches gain less: over 12 programs 4 issues are 27 %
  faster than 2, and Linux boots 13 % faster, both at the same clock. `memcpy`, `mm` and `towers` gain 2 % at most.
* **Power.** The clock tree and the registers together need 61 to 73 % of the power, the memories only 10 to 11 %. A wider core has more registers, larger queues
  and longer wires. From 2 to 4 issues its power therefore grows faster than its speed: 57 % more power for 41 % more CoreMark at the same clock.
* **Area.** Memories take about half of each die (45 to 53 %). The caches of these layouts have the same size at every width (the default with 4 issues now is a D-cache of 32 instead of 16 KiB), so 1 issue saves less area than you might expect. With 2 issues
  the D-cache has a second copy for the second load per cycle. With 4 issues the I-cache data and the BTB need twice as many macros and the direction predictor nearly three times as many. Only half of
  the words in those I-cache data macros are used, so a macro of the right size would make that die smaller.
* **Efficiency.** 2 issues lead in both respects. 1 issue draws less power but takes longer, so it needs 28 % more energy for the same work. 4 issues need 12 % more.

**Power for a given performance.** Nearly all of the power follows the clock (leakage is about 3 %), so a wide core with a slower clock can beat a narrow one at full speed.
Estimated from the table above, at the same voltage:

| CoreMark needed | 1 issue | 2 issues | 4 issues, default |
|--:|--:|--:|--:|
| 1,000 | 337 mW at 305 MHz | 276 mW at 171 MHz | 323 mW at 122 MHz |
| 2,000 | 653 mW at 610 MHz | 523 mW at 342 MHz | 598 mW at 243 MHz |
| 3,500 | – | 894 mW at 599 MHz | 1,012 mW at 425 MHz |
| 5,000 | – | – | 1,425 mW at 608 MHz |

2 issues need the least power for every performance that they reach. Above about 3,620 CoreMark, only 4 issues are fast enough.

### Which one to take

| You want | Take | What you get and what it costs |
|---|---|---|
| The most speed from one program that computes | **4 issues** | 38 % more CoreMark than with 2 issues, for 57 % more power at the same clock and a die 70 % larger |
| The least energy for a given task | **2 issues** | 22 % less energy than with 1 issue and 10 % less than with 4 while it works |
| A good balance of speed, power and area | **2 issues** | 80 % more CoreMark than with 1 issue, for 39 % more power at the same clock and a die 29 % larger |
| Linux, or programs that mostly wait for memory and branches | **2 issues** | 4 issues are only 13 % faster in the Linux test, for the same extra power and area as above |
| The smallest die | **1 issue** | 23 % smaller than with 2 issues, for 45 % less CoreMark |
| The lowest power at a fixed clock | **1 issue** | 28 % less than with 2 issues while it runs. If you can lower the clock instead, 2 issues are better |
| An FPGA of the size of an XCKU5P | **2 issues** | The whole system takes 67 % of its LUTs at 100 MHz, with 1 issue 39 %. 4 issues fit only with smaller queues: 83 % of the LUTs and 18 % faster than 2 issues in seven small programs, but little room for anything else, see [docs/fpga.md](docs/fpga.md) |

### Changing single structures

Every size can be set on its own. This is what the 4-issue core loses with smaller structures, per MHz:

| Option | CoreMark/MHz, `-O2` | Change | Speed over 12 programs | When it makes sense |
|---|--:|--:|--:|---|
| default: `ROB=128 BTB=2048 SQ=16 SB=8` | **8.23** | | | |
| `ROB=64` | 7.99 | -3 % | not measured | Yes, if area counts: half the reorder buffer for a small loss |
| `ROB=32` | 6.54 | -21 % | not measured | No: only 12 % faster than the much smaller core with 2 issues and 64 entries |
| `BTB=1024` | 8.24 | 0 % | 0 % | For small programs. Large ones have more branches than these tests, so keep 2048 |
| `SQ=8` | 8.22 | 0 % | -6 % | Rarely: Dhrystone loses 24 %, sorting and copying about 13 % |
| `SB=4` | 8.24 | 0 % | -3 % | Possible, the loss is small |
| `SB=0` | 5.54 | -33 % | -49 % | No |
| `BTB=0` | 2.02 | -75 % | -56 % | No: without it a wide core has no use for its width |
| `OOO=0`, in order | 3.90 | -53 % | -32 % | For comparisons only: it saves 3 % of the logic with 2 issues, and the synthesis reaches 431 instead of 642 MHz |

Larger structures than the default bring 1 % at most for CoreMark and over the 12 programs; Dhrystone alone gains 13 % with `SQ=32`. Only the three default cores have been through the layout, so the power and area that smaller structures save have not
been measured in 45 nm. On an FPGA, half the reorder buffer and other smaller sizes bring the core with 4 issues from 257,621 to 194,290 LUTs for about 2 % less speed. Another size of the BTB also needs other memory macros in `rtl/lv_top.sv`. Example: `make coremark ISSUE=4 ROB=64`, and `make synth` with the same options.

### How far to trust the numbers

They come from layouts in the open Nangate 45 nm library, up to the clock tree and the repair of all late paths. The layouts are **not routed**: wire lengths are estimated
from the placement, and the reserve at 600 MHz is small (34, 54 and 21 ps with 1, 2 and 4 issues). Clock and power are for the typical corner only (1.1 V, 25 °C). The power while the core
is idle has not been measured. A newer process gives other values, but the three cores should compare in a similar way.
The layouts are from before Zicboz, Svpbmt, Svnapot, Zfa, Zfhmin, pointer masking and Sscofpmf were added, and from before the D-cache got more miss registers, the core more event counters and the branch predictor longer histories. The steps are in [docs/layout.md](docs/layout.md).

There is no cache coherence, so several small cores cannot replace a wide one: this is a single-core design.

![Floorplan and placement of the cores with 1, 2 and 4 issues in 45 nm](docs/floorplan.png)

The layouts of the three cores at one scale: every standard cell as a dot in the colour of its unit, the memories as boxes.

### Performance matrix

CoreMark/MHz with `-O2` / with `-O3` and unrolling, 10 iterations:

| | 1 issue | 2 issues | 4 issues, default |
|---|--:|--:|--:|
| Out of order, with BTB and store buffer | **3.28 / 3.47** | **5.84 / 6.07** | **8.23 / 8.46** |
| In order, `OOO=0` | 2.68 / 2.93 | 3.53 / 3.91 | 3.90 / 4.42 |
| No store buffer, `SB=0` | 3.23 / 3.12 | 4.75 / 4.39 | 5.54 / 5.46 |
| No BTB, `BTB=0` | 1.56 / 1.68 | 1.84 / 2.00 | 2.02 / 2.20 |

How to read the picture: the top table is the PPA table from above. In the blue tables darker means faster, and a black frame marks the default size of each width. If the
cells next to the frame have the same colour, the smaller size costs little. The orange table shows which programs use a wide core and which do not.
Click on it for the full size.

[![Performance matrix: clock, power and area, CoreMark/MHz for all sizes, and instructions per cycle of each program](docs/performance_matrix.png)](docs/performance_matrix.png)

With 100 iterations 1, 2 and 4 issues reach 3.29, 5.89 and 8.49 CoreMark/MHz with `-O2`, and 3.49, 6.16 and 8.71 with `-O3`. All measurements and how they were
made are in [docs/benchmarks.md](docs/benchmarks.md).

## Verification

| Check | Command | Result |
|-------|---------|--------|
| riscv-tests, bare metal and with virtual memory | `make isa` | 324 of 324, with four memory timings |
| Random programs with page faults, interrupts and pointers with tags; devices and pages that are not cached mixed with memory; page tables with all sizes of pages that change during page walks; cache operations with a DMA device; loads that need the data of stores shortly before them | `make stress STRESS_N=300` | 1200 of 1200, 40 million instructions, 522,000 traps |
| Decoders against Spike: 55 million encodings in 6 machine states, all compressed instructions | `make decode` | 57 million cases, no difference |
| All 4096 CSR addresses in M, S and U mode | `make csr` | 16 of 16, 12 million instructions |
| Floating-point units against SoftFloat | `make fpu FPU_N=10000000` | 10 million results, no difference |
| Directed tests: bugs found with Linux, Zephyr, random programs, the architecture tests and a review; memory protection, also with random regions; store-to-load forwarding; cache operations; Svinval, Zawrs, Svnapot, Svpbmt; pointer masking; what the profile RVB23 demands beyond the other suites; event counters and all kinds of events; instructions with constant time (Zkt); bus errors | `make directed` | 38 of 38, three of them with 7 more memory delays |
| Debugger over JTAG: registers, memory, steps, breakpoints, reset, stopped clock; random programs stopped at any place | `make jtag` | 14 of 14 |
| RISC-V architecture tests (riscv-arch-test, ACT4) | `make archtest` | 602 of 602, 7.3 million instructions; see below |
| FreeRTOS, four programs | `make freertos` | 4 of 4, 14 million instructions |
| Zephyr, 24 of its own tests for the kernel, user mode and memory protection | `make zephyr` | 24 of 24, 161 million instructions, about 1 hour |
| Linux boot and self test | `make linux-test COSIM=1` | passes, 103.1 million instructions compared |

The table is for the default core with 4 issues. With 2 issues everything but Zephyr and Linux has run as well, with 1 issue everything but these two and FreeRTOS; both with
400 random programs. In-order issue, short queues, a core without a store buffer and the sizes of the FPGA system with 4 issues are tested with riscv-tests, the directed tests, a part of the architecture tests and
68 random programs each.

These results are from a complete run with 8 miss registers and the larger performance monitoring unit. Zephyr and Linux ran with 4 issues only; with 2 issues they passed with the
version before. Zfhmin, pointer masking, the D-cache of 32 KiB, the faster way from stores to loads with random programs of its own, and 15 more directed tests, most of them for the
profile RVB23, came later: the complete run with them has not ended yet.

All of these except `make fpu` run in lockstep with Spike: every committed instruction is
compared, including its result, traps with `mtval` and `stval`, every access to a device, and the memory at the end.
Values that legally differ are taken from the core: device reads, `time`, `cycle`, `instret`, the event counters with their overflow bits, and `mip`, the moment of an
interrupt, and failing `sc` instructions. Errors in exactly these values would not be noticed. Spike has no cache and no event counters, and does not look at the memory
type of a page, so programs that depend on these, such as `sw/tests/cbo.S`, `hpm.S` and `svpbmt.S`, check their own results. What the specification leaves to
the implementation is set in `sim/spike_tessara_rv64.h`. This file also corrects Spike where it differs from the text of the specification: an `sc` to a place without memory has to
report the address after the pointer masking, not the one before it.

**Profile RVB23.** The tables in [docs/architecture.md](docs/architecture.md#profile-rvb23) name the tests of every mandatory extension. For conditions that the suites leave out there are programs in
`sw/tests`: `hints.S` (instructions without an effect), `lrsc.S` (reservations, also with a device that writes to them, and loops that have to come to an end), `patch.S` (instructions that change while they
are fetched), `ptebits.S` (every bit of the page tables), `asid.S` (address spaces, fences, and entries that change without one), `smode.S` (registers of S mode), `strap.S` (its traps) and `sstc.S` (its timer).
What Spike cannot follow runs in a second version of `lrsc.S` and `asid.S`, and in `patch.S`; these check their own results.

**Architecture tests.** The expected results come from Spike, set up like Tessara-RV64 (`sw/archtest/ref.cpp`), not from the Sail model
that the RISC-V project uses, so this is no official certification run. `sw/archtest/tessara_rv64.yaml` describes the core;
the framework picks the tests that apply to it. Differences from the original tests:

* `sw/archtest/fix_tests.py` corrects tests that do not work with memory protection regions of 4 KiB, and `Sm-00` gets a `fence` between a store
  to `mtime` and a read of `time`. It switches on the tests of Svnapot, Svpbmt and of cache-block operations with page tables: the suite leaves them out because the Sail
  model does not know these extensions. Two of them get 16 equal entries for a page of 64 KiB, as the specification demands.
* Left out: `pmpsm_cfg_A_tor_zero`. It stores to address 0, where Tessara-RV64 has nothing and ignores the error, but Spike has its debug module.
* The suite has no tests for Zawrs, Svinval, Sscofpmf and pointer masking. `sw/tests/svinval.S`, `sw/tests/hpm.S`, `sw/tests/ptrmask.S` and the random programs cover them.
* `Zicbom-cbo.inval` runs without Spike and only checks itself. It invalidates lines that it has just written, and Spike has no cache that
  could lose them.
* Left out: `InterruptsSm`. The generator of this version cannot make it, and the project leaves it out as well.

## Running it

Use GNU Make and Docker with Linux containers for ASIC synthesis, place and route, and PDF builds on Linux, Windows, and macOS.
For ASIC setup, including the Nangate45 platform and tool images, see [docs/layout.md](docs/layout.md#computers).

On Windows, run `make help` from PowerShell or cmd to list the simulation and software targets available through Docker Desktop.
`make sim-run` runs the built-in fence/CSR smoke test against Spike and prints cycle, instruction and cache statistics.
Use `make sim-run SIM_ARGS=--help` for the simulator options or `make sim-run "SIM_ARGS=--cosim --stats path/to/program.elf"` to run an ELF in the project directory.
Set the same build options, such as `ISSUE=2` or `FAST=1`, across commands to use the same simulator variant in `build/docker-sim`.
`make bench` builds and runs the bare-metal benchmarks and writes individual logs to `build/docker-sim/bench/`. The Windows Docker image supplies pinned `riscv-tests` sources. A project checkout at `build/dl/riscv-tests/src` takes precedence when it includes the `env` submodule.
The DDR5 model tests and RTL tests use the same Docker wrapper. The Windows CoreMark image includes a pinned upstream source tree.
A checkout in `build/dl/coremark` takes precedence, and `CM_SRC` selects a custom source tree. The default 10-iteration run reports CRC-checked simulator scores. Its logs retain the upstream 10-second validation message.
Embench, FreeRTOS, Zephyr, and the architecture tests need the source inputs listed below. Set custom input paths relative to the project or under `/work` inside the container.
On Windows, Linux image builds write to `build/linux`. Boot targets look for OpenSBI at `build/dl/opensbi/fw_dynamic.bin` or the path set by `OPENSBI`.
Gate simulation requires a synthesized netlist and the Nangate Liberty file. FPGA targets run with native Vivado on Windows and Linux. Board programming and UART targets require the board and cable or serial adapter described in [docs/fpga.md](docs/fpga.md).
The native Linux and macOS simulation workflows use Verilator 5, a `riscv64-unknown-elf` GCC, Spike with its libraries in `RV` (default `~/opt/riscv`), Python 3 and `dtc`. The Linux image build uses Docker on all three platforms.

`make user-guide-pdf` renders `docs/datasheet.pdf` with `docs/tessara-datasheet-theme.yml` and `docs/Tessara-RV64_Product_Brief_EN.pdf` with `docs/tessara-theme.yml`.
If a PDF viewer holds either output open, the target saves the affected PDF in a new `docs/updated-*` folder and prints its path.

```bash
make help           # available targets and options
make sim            # build the simulator
make sim-run        # run the Windows smoke test or use SIM_ARGS to select a program
make bench          # benchmarks
make coremark       # CoreMark in lockstep, 10 iterations (CM_ITER=100 for more), built by GCC and, if there is one, by Clang
make embench        # Embench-IoT 2.0 in lockstep, speed against a Cortex-M4; EMB_VER=1.0, EMB_SETS="o2 o3 clang"
make isa            # instruction set tests
make ddr5-test      # checks the DDR5 memory model of the testbench against the spacing rules of the standard
make ramulator-test # the DDR5 model and Ramulator 2 against each other: rules, latency, bandwidth
make ddr5-tile      # pictures stored in rows and in tiles on the DDR5 model; make tile DDR5=4800B: on the core
make archtest       # RISC-V architecture tests; ACT_EXT=PMPSm,Sv for some of them
make jtag           # debugger tests over the JTAG port; JTAG_SEEDS="7 8 9" for other random programs
make freertos       # FreeRTOS programs
make zephyr         # Zephyr's own tests (the compiler runs in Docker)
make linux-test     # boot Linux, run a self test, power off
make linux          # boot Linux to a shell on this terminal, leave with Ctrl-]
make -C syn         # list of the targets for memories, synthesis and layout, all in Docker
make -C syn check   # does this computer have what synthesis and layout need? (macOS, Linux, Windows)
make synth          # Nangate45 synthesis and timing with OpenRAM
make synth PLATFORM=asap7 PDK=/path/to/asap7  # ASAP7 synthesis timing with FakeRAM
make ppa PLATFORM=asap7 CORNER=WC            # post-route PPA from an ASAP7 routed checkpoint
make gate-sim       # simulator with the synthesized gates beside the RTL, stops at the first difference; same options
make pnr            # placement, clock tree, routing, layout and design rule check (docs/layout.md)
make user-guide-pdf # themed datasheet and English product brief in docs/
make -C syn sram    # SRAM macros with OpenRAM (slow); then make -C syn lib puts them into syn/memory/openram/lib
make fpga ISSUE=2   # bitstream for the XCKU5P board with Vivado, also on Windows; fpga-sim, fpga-prog, fpga-run: docs/fpga.md
```

* `CLANG=path` chooses the Clang for the third CoreMark build. It needs the RISC-V target, which the Clang of Xcode does not have; the one of Homebrew
  (`brew install llvm`) has it and is found by itself. Without such a Clang, or with `CLANG=`, `make coremark` runs the two builds of GCC only.
* `FAST=1` leaves out assertions. `TRACE=1` adds waveforms (`--wave file.fst`).
* `WAVE=1` enables waveform support and writes an FST automatically when the RTL simulator runs.
  For example, `make sim-run WAVE=1 SIM_ARGS="--cosim program.elf"` writes `program.fst`.
  `make coremark WAVE=1` writes one FST next to each CoreMark ELF.
  An explicit `--wave` path takes precedence, and `--wave-from` and `--wave-to` limit the capture to a cycle range.
  Binary-only runs append `.fst` to the first image path. Runs without an image use `wave.fst`.
  See the [RTL waveform debug guide](docs/debug-guide.md) for signal groups, Surfer views, and the [Surfer command file](docs/debug-waveforms.sucl). An optional GTKWave save file is also available.
* `make coremark KANATA=1` writes a `.kanata` pipeline trace next to each CoreMark ELF, for example
  `build/coremark/coremark_o2_10.kanata` (`build/docker-sim/coremark/` on Windows). Open the file in
  [Onikiri2 Kanata](https://github.com/onikiri/onikiri2/wiki/ログのフォーマット).
  The trace follows the [architecture pipeline](docs/architecture.md#pipeline) from `F0`, `F1`, `F2`, and `IB` through
  `D`, `RN`, `DS`, `IS`, and `RR`, then shows `EX` or the `M1`–`M4` memory stages as applicable.
  `F2:ICMISS` marks cycles spent waiting for missing I-cache data after the initial `F2` lookup.
  `DCMISS` marks cycles spent waiting for the required D-cache fill beat after `M4`.
  `STADDR` and `STDATA` mark cycles when a load is blocked by an older store's address or forwarding data, respectively.
  `ITLBMISS` marks the frontend's wait for instruction translation before it retries the fetch.
  `DTLBMISS` marks data translation waits for loads, stores, and atomic memory operations.
  Each `RR` entry names its issue port. The default four-wide core uses `RR:I0`–`RR:I3` for integer,
  `RR:L0`–`RR:L1` for loads, `RR:SA` for store addresses, and `RR:FP` for FP.
  On cores with a shared memory port, `RR:M0-LD` and `RR:M0-SA` show the two uses of port 0.
  To add the synchronized Issue ports panel to a standalone Konata 1.2.0 viewer, run
  `python3 sim/patch_konata_issue_ports.py path/to/index.html build/konata-ports.html`.
  The panel includes configured ports that stay idle and uses one row for a shared memory port.
  Zoom in for one cell per cycle. When several cycles fit in one pixel, the panel marks it active if any of those cycles were active.
  `C` marks completion before retirement. Instructions inherit the fetch timing of their first halfword.
  Each instruction label includes its PC, raw encoding, and Spike disassembly.
  Dependency arrows connect dispatched instructions to the producers of their integer and floating-point register operands.
  Loads also link to the stores that supplied bytes through the store queue or the coalescing write buffer.
  The trace assigns register dependencies type `0` and forwarding dependencies type `1` so viewers can color them separately.
  In-flight instructions at simulation exit are marked as flushed. Full benchmark traces can be large.
  For another ELF, use `make sim-run KANATA=1 SIM_ARGS="--kanata build/run.kanata program.elf"`.
* `TOP=1` simulates `rtl/lv_top.sv`, the core with models of its OpenRAM macros, for example `make isa TOP=1`.
* `DEFS="+define+LV_FP_LAT_FMA_D=6" TAG=_fma6` builds a variant in its own directory.
* `RTLD=folder` and `SIMD=folder` take the RTL and the testbench from other folders, for example to compare with an older state.
  Such a simulator has its own directory as well.
* `DEFS="+define+LV_RF_TILES" TAG=_tiles` simulates the register files as they are synthesized. The normal
  build uses a faster model of them.
* `DDR5=4800B` puts a DDR5 memory behind the AXI port instead of the fixed delay of 60 cycles, for every target that runs programs:
  `make bench DDR5=4800B`, `make linux-test DDR5=5600B,clk=1000,ch=1`. `clk` is the clock of the core in MHz, 600 without it.
  The default controller is [Ramulator 2](https://github.com/CMU-SAFARI/ramulator2). That is a simulator of its own (`RAMULATOR=1`, set by itself with `DDR5=`),
  which needs the sources in `build/dl/ramulator2`. No CMake is needed; the first build takes half a minute.
  `DDR5=4800B,model=own` selects the controller in `sim/ddr5.h` instead.
  All parameters: [docs/benchmarks.md](docs/benchmarks.md#ddr5-memory). The simulator option is `--ddr5`.
* `build/obj/Vtb_top --help` lists the simulator options.
* `--jtag 9824` opens the JTAG port of the simulated core to a debugger on this machine (`remote_bitbang`, the protocol of
  OpenOCD). With `--jtag-wait` time only passes while the debugger sends something, so runs can be repeated exactly.
  `sim/jtag.py` is a small debugger library in Python. `sw/openocd.cfg` is meant for OpenOCD, but has not been tried with it.
* `--gate` stops the clock of the core in WFI while no interrupt, bus transfer or debugger needs it, as a system may do.
* A Linux boot simulates 120 million cycles and takes 20 to 30 minutes, with `ISSUE=2` 142 million and 15 to 20 minutes.

Third-party sources are not part of this directory tree. They are expected in `build/dl`:

| Path in `build/dl` | Source |
|--------------------|--------|
| `riscv-tests/src` | github.com/riscv-software-src/riscv-tests with its `env` submodule |
| `coremark` | the five `.c` files and `coremark.h` of github.com/eembc/coremark |
| `embench-iot` | a clone of github.com/embench/embench-iot; its history has both versions, 2.0 is commit 09c2ed8c |
| `riscv-arch-test` | github.com/riscv/riscv-arch-test, branch `act4`, commit 2b1d76fb; run `uv sync --frozen --no-dev` in the checkout using the environment that will run the tests (Linux in Docker for Windows) |
| `freertos` | github.com/FreeRTOS/FreeRTOS-Kernel, 11.2.0 |
| `zephyr` | github.com/zephyrproject-rtos/zephyr, 4.5.1; its Python tools: see `sw/zephyr/build.sh` |
| `linux/linux-6.12.123.tar.xz` | cdn.kernel.org |
| `busybox/busybox-1.36.1.tar.bz2` | busybox.net |
| `ramulator2` | github.com/CMU-SAFARI/ramulator2, commit 7bead6cb; in its folder `ext`: `yaml-cpp` (github.com/jbeder/yaml-cpp, 0.9.0) and `fmt` (github.com/fmtlib/fmt, 10.2.1). Required by `make ramulator-test` and by `DDR5=` unless `model=own`. Set `RAM_SRC` for a different checkout path. |

`make linux-image` then builds kernel and root file system in Docker. OpenSBI is taken from
`OPENSBI` (default on Linux and macOS: the `fw_dynamic` image that comes with QEMU). `make clean` keeps `build/dl` and the Linux image.

## Directories

| Path | Content |
|------|---------|
| `rtl/` | the core; `files.f` is the compile order, `lv_core.sv` its top level; `lv_top.sv`: the core with its SRAM macros |
| `sim/` | testbench, DDR5 (own and Ramulator) and SRAM models, Spike comparison, FPU test; `gate/`: simulation and comparison of netlists |
| `sw/` | tests, benchmarks and the random program generator; `archtest/`, `freertos/`, `zephyr/`: what these need for Tessara-RV64 |
| `linux/` | kernel configuration, root file system, device tree |
| `docker/` | shared container build for ASIC orchestration, Windows simulation and PDFs |
| `syn/common/` | shared synthesis scripts, timing constraints and report tools |
| `syn/platforms/nangate45/pnr/` | layout with OpenROAD and KLayout, one script per step; see [docs/layout.md](docs/layout.md) |
| `syn/platforms/asap7/` | ASAP7 standard-cell synthesis and pre-layout OpenSTA timing |
| `syn/memory/openram/` | makes the SRAM macros with OpenRAM, simulates their circuits and exports them to `syn/memory/openram/lib` |
| `syn/memory/fakeram/` | adapts ASAP7 FakeRAM timing models to the SRAM ports of `lv_top.sv` |
| `syn/build/` | results of synthesis and layout, not in the repository |
| `fpga/` | system for an XCKU5P board: RTL, DDR4 controller, boot program, test, its own Makefile; see [docs/fpga.md](docs/fpga.md) |

The devices in the testbench (UART, PLIC, CLINT, a DMA device that copies lines, memory with its DDR5 controller) are C++ models. They are not RTL.

## License

Copyright 2026 Kuoping Hsu. Tessara-RV64 is licensed under the [Apache License, Version 2.0](LICENSE); every Verilog file has the notice in its
header. Two files come from other projects and keep their own license, which is in the file:

| File | From | License |
|------|------|---------|
| `sw/archtest/rvmodel_macros.h` | riscv-arch-test | BSD-3-Clause |
| `sw/freertos/samples/perf.c` | Cadence Design Systems | MIT |

What `make` needs from [other projects](#running-it) in `build/dl` is not part of this repository and has licenses of its own.
