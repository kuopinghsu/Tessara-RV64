# Tessara-RV64: a 64-bit dual-issue out-of-order RISC-V core

A RV64GC core in SystemVerilog, simulated with Verilator. It boots Linux 6.12 to a shell.

* RV64IMAFDC, Zba/Zbb/Zbs/Zicond, Zicbom, Sstc; M/S/U mode; Sv39 MMU; physical memory protection with 16 entries
* Two instructions fetched, renamed and committed per cycle, up to five issued; 64-entry reorder buffer
* Two loads, or a load and a store, per cycle
* 32 KiB I-cache, 16 KiB D-cache (non-blocking, with prefetcher), BTB, TAGE branch predictor, instruction buffer, write buffer, two TLB levels
* All memories are SRAM ports on the top level
* Floating-point interface with a separate latency for each operation class, single and double precision
* One AXI4 master, 128 bits
* JTAG port with a RISC-V debug module: halt, single step, software breakpoints, all registers, memory through the program buffer

| Document | Content |
|----------|---------|
| [docs/architecture.md](docs/architecture.md) | pipeline, structures, mechanisms, limits |
| [docs/interfaces.md](docs/interfaces.md) | use in a system on a chip, options, SRAM ports, floating-point interface, AXI, other ports |
| [docs/benchmarks.md](docs/benchmarks.md) | performance for 1, 2 and 4 issues, in order and out of order, for all sizes; clock and area |
| [docs/layout.md](docs/layout.md) | placement, routing and rule check in 45 nm |
| [docs/fpga.md](docs/fpga.md) | a system with DDR4, UART and JTAG on an XCKU5P board, for 1 and 2 issues, and 4 as a trial |

## Results

Simulated with 60 cycles from a read request to the first data beat.

| Program | Instructions per cycle | Note |
|---------|------------------------|------|
| CoreMark, `-O2` | 1.76 | 5.89 CoreMark/MHz |
| CoreMark, tuned `-O3` | 1.73 | 6.16 CoreMark/MHz, flags in `sw/coremark.mk` |
| Dhrystone | 1.80 | 3.55 DMIPS/MHz, see below |
| rsort, multiply, vvadd | 1.68, 1.99, 1.96 | |
| mm (double-precision matrix multiply) | 1.52 | 1.78 flops per cycle |
| qsort, median | 0.67, 1.07 | limited by unpredictable branches |
| Linux boot and self test | 0.72 | 94.6 million instructions, 131 million cycles; limited by cache misses and branches |

CoreMark is the 2K performance run with 100 iterations (GCC 15.2); all check values are
correct. It is not an official score: the rules ask for a run of at least 10 seconds, which
would take hours in simulation. 10 iterations, as in [docs/benchmarks.md](docs/benchmarks.md), give up
to 2 % less, because the branch predictor is still learning.

Dhrystone uses the `strcmp` and `strcpy` in `sw/bench/rt.c`, which are written with the
Zbb instruction `orc.b`. Do not compare the number with results from a plain C library.

**Clock.** Synthesis of `rtl/lv_top.sv` with Yosys for the open Nangate 45 nm library gives 1.57 to 1.61 ns (621 to 637 MHz) at 1570 kGE
without the SRAMs; the range comes from the random search of the gate sizing. The SRAM macros come from OpenRAM and have the timing of
circuit simulations. The layout, up to the clock tree and the repair of all late paths, meets 600 MHz with 7 ps to spare. Its wires are
estimated from the placement, it is not routed, and it was made before Zicbom was added: see [docs/layout.md](docs/layout.md). These are
numbers for comparing versions of the RTL, not for a sign-off: typical corner only.

![Floorplan and placement of the 2-issue core in 45 nm](docs/floorplan.png)

The layout of the 2-issue core, 1.55 × 3.23 mm: left the memories and pins, right every standard cell in the colour of its unit.

**Other sizes.** The core can be built for 1, 2 or 4 issues, in order or out of order, and with other sizes of the BTB, the store
queue, the store buffer and the reorder buffer. With 4 issues it reaches 8.37 CoreMark/MHz with `-O2` and 8.66 with `-O3`,
with 1 issue 3.29 and 3.49. All measurements are in [docs/benchmarks.md](docs/benchmarks.md).

## Verification

| Check | Command | Result |
|-------|---------|--------|
| riscv-tests, bare metal and with virtual memory | `make isa` | 324 of 324, with four memory timings |
| Random programs with page faults and interrupts; devices mixed with memory; page tables that change during page walks; cache operations with a DMA device | `make stress STRESS_N=300` | 1200 of 1200, 39 million instructions, 543,000 traps |
| Decoders against Spike: 55 million encodings in 6 machine states, all compressed instructions | `make decode` | 57 million cases, no difference |
| All 4096 CSR addresses in M, S and U mode | `make csr` | 16 of 16, 12 million instructions |
| Floating-point units against SoftFloat | `make fpu FPU_N=10000000` | 10 million results, no difference |
| Directed tests: bugs found with Linux, Zephyr, random programs, the architecture tests and a review; memory protection, also with random regions; cache operations; bus errors | `make directed` | 28 of 28, and one more with 7 memory delays |
| Debugger over JTAG: registers, memory, steps, breakpoints, reset, stopped clock; random programs stopped at any place | `make jtag` | 14 of 14 |
| RISC-V architecture tests (riscv-arch-test, ACT4) | `make archtest` | 498 of 498, 6.9 million instructions; see below |
| FreeRTOS, four programs | `make freertos` | 4 of 4, 12 million instructions |
| Zephyr, 24 of its own tests for the kernel, user mode and memory protection | `make zephyr` | 24 of 24, 150 million instructions, about 1 hour |
| Linux boot and self test | `make linux-test COSIM=1` | passes, 94.6 million instructions compared |

The table is for the default core with 2 issues. With 1 and 4 issues, the architecture tests, riscv-tests, directed tests, CSR and debugger
tests pass as well, and 400 random programs each. Linux also passes with 4 issues; that run was made before the options
for the reorder buffer and the in-order mode were added. FreeRTOS and Zephyr ran with 2 issues only. The sizes of the reorder buffer and the
in-order mode are tested with riscv-tests, the directed tests, a few random programs and CoreMark.

All of these except `make fpu` run in lockstep with Spike: every committed instruction is
compared, including its result, traps with `mtval` and `stval`, every access to a device, and the memory at the end.
Values that legally differ are taken from the core: device reads, `time`, `cycle`, `instret` and `mip`, the moment of an
interrupt, and failing `sc` instructions. Errors in exactly these values would not be noticed. Spike has no cache, so programs that depend on
one, such as `sw/tests/cbo.S`, check their own results. What the specification leaves to
the implementation is set in `sim/spike_tessara_rv64.h`.

**Architecture tests.** The expected results come from Spike, set up like Tessara-RV64 (`sw/archtest/ref.cpp`), not from the Sail model
that the RISC-V project uses, so this is no official certification run. `sw/archtest/tessara_rv64.yaml` describes the core;
the framework picks the tests that apply to it. Differences from the original tests:

* `sw/archtest/fix_tests.py` corrects tests that do not work with memory protection regions of 4 KiB, and lets `Sm-00` expect that the
  counters go on, because Tessara-RV64 has no `mcountinhibit`. `Sm-00` also gets a `fence` between a store to `mtime` and a read of `time`.
* Left out: `pmpsm_cfg_A_tor_zero`. It stores to address 0, where Tessara-RV64 has nothing and ignores the error, but Spike has its debug module.
* `Zicbom-cbo.inval` runs without Spike and only checks itself. It invalidates lines that it has just written, and Spike has no cache that
  could lose them.
* Left out: `InterruptsSm`. The generator of this version cannot make it, and the project leaves it out as well.

## Running it

Needed: Verilator 5, a `riscv64-unknown-elf` GCC, Spike with its libraries in `RV`
(default `~/opt/riscv`), Python 3, `dtc`. For the Linux image and for synthesis also Docker. On Windows all of this needs WSL2, which has not
been tried yet; synthesis and layout need less and also run from PowerShell with Docker Desktop, see [docs/layout.md](docs/layout.md#computers);
the FPGA system needs only Vivado and also runs from PowerShell, see [docs/fpga.md](docs/fpga.md).

```bash
make help           # this list; on Windows outside WSL2 only synthesis, layout and the FPGA
make sim            # build the simulator
make bench          # benchmarks
make coremark       # CoreMark in lockstep, 10 iterations (CM_ITER=100 for more)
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
make synth ISSUE=4  # synthesis and timing report of the core with 1, 2 or 4 issues (needs the Nangate library in PDK)
make gate-sim       # simulator with the synthesized gates beside the RTL, stops at the first difference; same options
make pnr ISSUE=4    # placement, clock tree, routing, layout and design rule check (docs/layout.md)
make -C syn sram    # SRAM macros with OpenRAM (slow); then make -C syn lib puts them into syn/lib
make fpga ISSUE=2   # bitstream for the XCKU5P board with Vivado, also on Windows; fpga-sim, fpga-prog, fpga-run: docs/fpga.md
```

* `FAST=1` leaves out assertions. `TRACE=1` adds waveforms (`--wave file.fst`).
* `TOP=1` simulates `rtl/lv_top.sv`, the core with models of its OpenRAM macros, for example `make isa TOP=1`.
* `DEFS="+define+LV_FP_LAT_FMA_D=6" TAG=_fma6` builds a variant in its own directory.
* `RTLD=folder` and `SIMD=folder` take the RTL and the testbench from other folders, for example to compare with an older state.
  Such a simulator has its own directory as well.
* `DEFS="+define+LV_RF_TILES" TAG=_tiles` simulates the register files as they are synthesized. The normal
  build uses a faster model of them.
* `DDR5=4800B` puts a DDR5 memory behind the AXI port instead of the fixed delay of 60 cycles, for every target that runs programs:
  `make bench DDR5=4800B`, `make linux-test DDR5=5600B,clk=1000,ch=1`. `clk` is the clock of the core in MHz, 600 without it.
  All parameters: [docs/benchmarks.md](docs/benchmarks.md#ddr5-memory). The simulator is the same; its own option is `--ddr5`.
* `DDR5=4800B,model=ramulator` uses the memory controller of [Ramulator 2](https://github.com/CMU-SAFARI/ramulator2) instead. That is a simulator
  of its own (`RAMULATOR=1`, set by itself with this value), which needs the sources in `build/dl/ramulator2`. No CMake is needed; the first build takes half a minute.
* `build/obj/Vtb_top --help` lists the simulator options.
* `--jtag 9824` opens the JTAG port of the simulated core to a debugger on this machine (`remote_bitbang`, the protocol of
  OpenOCD). With `--jtag-wait` time only passes while the debugger sends something, so runs can be repeated exactly.
  `sim/jtag.py` is a small debugger library in Python. `sw/openocd.cfg` is meant for OpenOCD, but has not been tried with it.
* `--gate` stops the clock of the core in WFI while no interrupt, bus transfer or debugger needs it, as a system may do.
* A Linux boot simulates 131 million cycles and takes 15 to 20 minutes.

Third-party sources are not part of this directory tree. They are expected in `build/dl`:

| Path in `build/dl` | Source |
|--------------------|--------|
| `riscv-tests/src` | github.com/riscv-software-src/riscv-tests with its `env` submodule |
| `coremark` | the five `.c` files and `coremark.h` of github.com/eembc/coremark |
| `riscv-arch-test` | github.com/riscv/riscv-arch-test, branch `act4`, commit 2b1d76fb; then `uv sync --frozen --no-dev` in it |
| `freertos` | github.com/FreeRTOS/FreeRTOS-Kernel, 11.2.0 |
| `zephyr` | github.com/zephyrproject-rtos/zephyr, 4.5.1; its Python tools: see `sw/zephyr/build.sh` |
| `linux/linux-6.12.123.tar.xz` | cdn.kernel.org |
| `busybox/busybox-1.36.1.tar.bz2` | busybox.net |
| `ramulator2` | github.com/CMU-SAFARI/ramulator2, commit 7bead6cb; in its folder `ext`: `yaml-cpp` (github.com/jbeder/yaml-cpp, 0.9.0) and `fmt` (github.com/fmtlib/fmt, 10.2.1). Only for `model=ramulator`; `RAM_SRC=` for another place |

`make linux-image` then builds kernel and root file system in Docker. OpenSBI is taken from
`OPENSBI` (default: the `fw_dynamic` image that comes with QEMU). `make clean` keeps
`build/dl` and the Linux image.

## Directories

| Path | Content |
|------|---------|
| `rtl/` | the core; `files.f` is the compile order, `lv_core.sv` its top level; `lv_top.sv`: the core with its SRAM macros |
| `sim/` | testbench, DDR5 (own and Ramulator) and SRAM models, Spike comparison, FPU test; `gate/`: simulation and comparison of netlists |
| `sw/` | tests, benchmarks and the random program generator; `archtest/`, `freertos/`, `zephyr/`: what these need for Tessara-RV64 |
| `linux/` | kernel configuration, root file system, device tree |
| `syn/` | synthesis script, gate sizing (`size.cpp`) and timing analysis (`sta.py`) |
| `syn/pnr/` | layout with OpenROAD and KLayout, one script per step; see [docs/layout.md](docs/layout.md) |
| `syn/openram/` | makes the SRAM macros with OpenRAM, simulates their circuits and exports them to `syn/lib` |
| `syn/lib/` | the SRAM macros of `lv_top.sv`: layouts, outlines, timing |
| `syn/build/` | results of synthesis and layout, not in the repository |
| `fpga/` | system for an XCKU5P board: RTL, DDR4 controller, boot program, test, its own Makefile; see [docs/fpga.md](docs/fpga.md) |

The devices in the testbench (UART, PLIC, CLINT, a DMA device that copies lines, memory with its DDR5 controller) are C++ models. They are not RTL.
