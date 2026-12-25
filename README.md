# LV: a 64-bit dual-issue out-of-order RISC-V core

A RV64GC core in SystemVerilog, simulated with Verilator. It boots Linux 6.12 to a shell.

* RV64IMAFDC, Zba/Zbb/Zbs/Zicond, Sstc; M/S/U mode; Sv39 MMU
* Two instructions fetched, renamed and committed per cycle, up to five issued; 64-entry reorder buffer
* Two loads, or a load and a store, per cycle
* 32 KiB I-cache, 16 KiB D-cache (non-blocking, with prefetcher), BTB, TAGE branch predictor, instruction buffer, write buffer, two TLB levels
* All memories are SRAM ports on the top level
* Floating-point interface with a separate latency for each operation class, single and double precision
* One AXI4 master, 128 bits

| Document | Content |
|----------|---------|
| [docs/architecture.md](docs/architecture.md) | pipeline, structures, mechanisms, limits |
| [docs/interfaces.md](docs/interfaces.md) | SRAM ports, floating-point interface, AXI, other ports |
| [docs/layout.md](docs/layout.md) | placement, routing and rule check in 45 nm |

## Results

Simulated with 60 cycles from a read request to the first data beat.

| Program | Instructions per cycle | Note |
|---------|------------------------|------|
| CoreMark, `-O2` | 1.75 | 5.86 CoreMark/MHz |
| CoreMark, tuned `-O3` | 1.73 | 6.15 CoreMark/MHz, flags in `sw/coremark.mk` |
| Dhrystone | 1.82 | 3.58 DMIPS/MHz, see below |
| rsort, multiply, vvadd | 1.68, 1.98, 1.94 | |
| mm (double-precision matrix multiply) | 1.52 | 1.79 flops per cycle |
| qsort, median | 0.67, 1.06 | limited by unpredictable branches |
| Linux boot and self test | 0.72 | 94.6 million instructions, 131 million cycles; limited by cache misses and branches |

CoreMark is the 2K performance run with 100 iterations (GCC 15.2); all check values are
correct. It is not an official score: the rules ask for a run of at least 10 seconds, which
would take hours in simulation. 10 iterations give 1 to 3 % less, because the
branch predictor is still learning.

Dhrystone uses the `strcmp` and `strcpy` in `sw/bench/rt.c`, which are written with the
Zbb instruction `orc.b`. Do not compare the number with results from a plain C library.

**Clock.** Synthesis of `rtl/lv_top.sv` with Yosys for the open Nangate 45 nm library gives 1.57 ns (638 MHz)
at 1521 kGE without the SRAMs. The SRAM macros come from OpenRAM and have the timing of circuit simulations. This is an
estimate for comparing versions of the RTL, not a sign-off number: typical corner, no placement, a fixed 3 fF of wire per
fanout. A real layout will be slower in the same process.

## Verification

| Check | Command | Result |
|-------|---------|--------|
| riscv-tests, bare metal and with virtual memory | `make isa` | 323 of 323, with four memory timings |
| Random programs with page faults and interrupts | `make stress STRESS_N=300` | 740 of 740, 61 million instructions |
| Floating-point units against SoftFloat | `make fpu` | 10 million results, no difference |
| Directed tests for bugs found with Linux and random programs | `make directed` | 9 of 9 |
| Linux boot and self test | `make linux-test COSIM=1` | passes, 94.6 million instructions compared |

All of these except `make fpu` run in lockstep with Spike: every committed instruction is
compared, including its result, traps and stores. Values that legally differ are taken from the
core: device reads, `time`, `cycle`, `instret` and `mip`, the moment of an interrupt, and failing
`sc` instructions. Errors in exactly these values would not be noticed.

## Running it

Needed: Verilator 5, a `riscv64-unknown-elf` GCC, Spike with its libraries in `RV`
(default `~/opt/riscv`), Python 3, `dtc`. For the Linux image and for synthesis also Docker.

```bash
make sim            # build the simulator
make bench          # benchmarks
make coremark       # CoreMark in lockstep, 10 iterations (CM_ITER=100 for more)
make isa            # instruction set tests
make linux-test     # boot Linux, run a self test, power off
make linux          # boot Linux to a shell on this terminal, leave with Ctrl-]
make -C syn         # list of the targets for memories, synthesis and layout, all in Docker
make -C syn synth   # synthesis and timing report (needs the Nangate library in LIBDIR)
make gate-sim       # simulator with the synthesized gates beside the RTL, stops at the first difference; same options
make -C syn pnr     # placement, clock tree, routing, layout and design rule check (docs/layout.md)
make -C syn sram    # SRAM macros with OpenRAM (slow); then make -C syn lib puts them into syn/lib
```

* `FAST=1` leaves out assertions. `TRACE=1` adds waveforms (`--wave file.fst`).
* `TOP=1` simulates `rtl/lv_top.sv`, the core with models of its OpenRAM macros, for example `make isa TOP=1`.
* `DEFS="+define+LV_FP_LAT_FMA_D=6" TAG=_fma6` builds a variant in its own directory.
* `DEFS="+define+LV_RF_TILES" TAG=_tiles` simulates the register files as they are synthesized. The normal
  build uses a faster model of them.
* `build/obj/Vtb_top --help` lists the simulator options.
* A Linux boot simulates 140 million cycles and takes 15 to 20 minutes.

Third-party sources are not part of this directory tree. They are expected in `build/dl`:

| Path in `build/dl` | Source |
|--------------------|--------|
| `riscv-tests/src` | github.com/riscv-software-src/riscv-tests with its `env` submodule |
| `coremark` | the five `.c` files and `coremark.h` of github.com/eembc/coremark |
| `linux/linux-6.12.123.tar.xz` | cdn.kernel.org |
| `busybox/busybox-1.36.1.tar.bz2` | busybox.net |
| `sv2v/sv2v-Linux` | github.com/zachjs/sv2v, release 0.0.13 (synthesis only) |

`make linux-image` then builds kernel and root file system in Docker. OpenSBI is taken from
`OPENSBI` (default: the `fw_dynamic` image that comes with QEMU). `make clean` keeps
`build/dl` and the Linux image.

## Directories

| Path | Content |
|------|---------|
| `rtl/` | the core; `files.f` is the compile order, `lv_core.sv` its top level; `lv_top.sv`: the core with its SRAM macros |
| `sim/` | testbench, SRAM models, Spike comparison, FPU test; `gate/`: simulation and comparison of netlists |
| `sw/` | tests, benchmarks and the random program generator |
| `linux/` | kernel configuration, root file system, device tree |
| `syn/` | synthesis script, gate sizing (`size.cpp`) and timing analysis (`sta.py`) |
| `syn/pnr/` | layout with OpenROAD and KLayout, one script per step; see [docs/layout.md](docs/layout.md) |
| `syn/openram/` | makes the SRAM macros with OpenRAM, simulates their circuits and exports them to `syn/lib` |
| `syn/lib/` | the SRAM macros of `lv_top.sv`: layouts, outlines, timing |
| `syn/build/` | results of synthesis and layout, not in the repository |

The devices in the testbench (UART, PLIC, CLINT, memory) are C++ models. They are not RTL.
