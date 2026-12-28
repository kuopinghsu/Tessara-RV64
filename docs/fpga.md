# Tessara-RV64 on an FPGA

`fpga/` has a complete system for a board with an AMD Kintex UltraScale+ XCKU5P (`xcku5p-ffvb676-1-e`) and one DDR4 chip of 1 GiB: the
core with one, two or four issues, DDR4 controller, UART, JTAG port for a debugger, timer, interrupt controller and a boot program. It
needs only Vivado, on Windows (PowerShell) or Linux: Vivado also has the simulator and the RISC-V compiler.

```powershell
cd fpga
make                    # list of the targets
make sim ISSUE=2        # test the system in the simulator of Vivado, about 5 minutes
make bit ISSUE=2        # bitstream build/xcku5p_i2/xcku5p_i2.bit;  ISSUE=1 and 4: build/xcku5p_i1/ and _i4/
make prog ISSUE=2       # load it into the FPGA, over the JTAG connector J4
make run ISSUE=2        # load the self test over the same cable, start it, show what it prints
make run PROG=x.elf     # the same with another program; a binary needs ADDR=
```

From the main folder: `make fpga`, `fpga-sim`, `fpga-prog`, `fpga-run`, with the same options. Other options: `MHZ=` for the clock of the
core, `BTB= SQ= SB= ROB= OOO=` as for the simulator in the main Makefile, `VIVADO=` for the path of Vivado.

## Results

After placement and routing, for 100 MHz (Vivado 2024.1, speed grade -1):

| | 1 issue | 2 issues | 4 issues, smaller sizes | XCKU5P has |
|---|--:|--:|--:|--:|
| LUTs | 83,566 (39 %) | 144,385 (67 %) | 179,377 (83 %) | 216,960 |
| of these the core with its memories | 66,379 | 127,174 | 168,144 | |
| of these the DDR4 controller | 8,185 | 8,177 | 7,993 | |
| CLBs, also those in part | 17,148 (63 %) | 25,415 (94 %) | 26,813 (99 %) | 27,120 |
| Registers | 67,198 (15 %) | 86,406 (20 %) | 82,980 (19 %) | 433,920 |
| Block RAMs (36 Kb) | 78 | 86 | 101.5 | 480 |
| DSP slices | 30 | 30 | 30 | 1,824 |
| Slack of the core clock, 10 ns | 1.971 ns | 1.223 ns | 1.077 ns | |
| Slack of all clocks: setup, hold | 0.484, 0.010 ns | 0.294, 0.010 ns | 0.349, 0.011 ns | |
| Power, estimate of Vivado | 1.7 W | 1.9 W | 2.1 W | |

All of these numbers are from before Zicboz, Svpbmt, Svnapot, Zfa and Sscofpmf were added for the profile [RVB23](architecture.md#profile-rvb23). With them the system has
only been simulated, with Verilator, and not built in Vivado. They add 1 to 2 % to the logic of the core, so **with 4 issues it is open whether the system still fits**: 99 % of
the CLBs were in use before.

The clock with the least slack is the 300 MHz of the DDR4 controller. A build takes about 35 minutes, with 4 issues an hour, and up to 15 GB
of memory. Now and then Vivado cannot read one of its own files while it generates the DDR4 PHY; `make bit` then repeats this step.

### 4 issues

With its normal sizes the core with 4 issues is larger than the FPGA: synthesis of the core alone gave 257,621 LUTs, 119 %. `ISSUE=4`
therefore takes smaller ones: 64 instructions in the reorder buffer, 96 integer registers, 8 checkpoints, 8 entries in each integer queue
and in the FP queue, 12 in the memory queue, 16 loads, 4 entries in the store buffer, and no port of their own for store addresses. With them the
system fits and reaches 100 MHz, but 99 % of the CLBs are in use, so there is little room for more.

The speed is the geometric mean of seven small programs in the simulator, at the same clock:

| | Speed |
|---|--:|
| 1 issue | 0.61 |
| 2 issues | 1.00 |
| 4 issues, sizes of `ISSUE=4` here | 1.18 |
| 4 issues, normal sizes, too large for this FPGA | 1.26 |

## Two JTAG ports

| Port | For | Cable |
|------|-----|-------|
| J4, the configuration port of the FPGA | `make prog`; `make run`: programs go directly into the DDR4, and their output comes back | the programmer of the board |
| J2, pins 21 to 25 | a debugger such as OpenOCD or GDB, connected to the debug module of the core | any JTAG adapter with 3.3 V |

`make run` needs no debugger. It uses the *JTAG to AXI Master* of Vivado: it holds the core in reset, writes the program into the memory,
writes the start address into a register, and lets the core run. The boot program then jumps to the program, and `make run` prints a copy
of what goes to the UART until the program ends (see *Test finisher* below) or Ctrl-C is pressed.

## Connections

UART and debugger are on the header J2, with 3.3 V. **J2 has no ground**: take it from J1 (pins 1 to 6, 13, 14) or J3 (pins 1 to 4). Do
not connect 5 V signals or the supply of an adapter.

| J2 pin | FPGA | Signal | Connect with |
|--------|------|--------|--------------|
| 19 | AF15 | `uart_txd` | RXD of a USB serial adapter with 3.3 V |
| 20 | AD15 | `uart_rxd` | TXD of the adapter |
| 21 | AF13 | `jtag_tck` | TCK of a debug adapter |
| 22 | AF14 | `jtag_tms` | TMS |
| 23 | AE13 | `jtag_tdi` | TDI |
| 24 | AE15 | `jtag_tdo` | TDO |
| 25 | AD13 | `jtag_trst_n` | TRST, may stay open |

UART: 115200 baud, 8 data bits, no parity, 1 stop bit. The core samples TCK with its own clock, so TCK must not be faster than a twentieth of it:
5 MHz with a core clock of 100 MHz. The instruction register has 5 bits, the IDCODE is `0x16464001`.

| LED | Meaning |
|-----|---------|
| V1 | the DDR4 is ready |
| V2 | blinks: the core is running |
| V3 | on: the program has ended without an error; blinks: with an error |

The board has no reset button. `make prog` starts everything again, a debugger can reset the system with `ndmreset`, a program with the finisher.

## Programs

The boot program checks the DDR4, reports on the UART and waits:

```
Tessara-RV64 on XCKU5P: 2-issue core, 100 MHz
DDR4: 1024 MiB ok
waiting for a program: make run
```

A program starts in machine mode with `a0` = hart number 0 and `a1` = `A1=` of the command line. `fpga/boot/ddr.ld`, `crt.S` and `soc.h` are a
starting point for programs without an operating system, `selftest.c` is an example.

`make run-uart PORT=COM5 PROG=x.elf` loads over the UART instead (`fpga/load.ps1`, about 11 KB per second) and then connects the terminal with the
program; Ctrl-] ends it. The commands are described in `fpga/boot/boot.c`.

| Address | Device |
|---------|--------|
| `0x0010_0000` | Test finisher: `0x5555` ends the program, `0x3333` with an error, `0x7777` resets the system |
| `0x0010_1000` | Information: DDR4 ready, clock in MHz, issues, start address from `make run` |
| `0x0200_0000` | CLINT: software and timer interrupt, `mtime` with 10 MHz |
| `0x0c00_0000` | PLIC: the UART is source 10 |
| `0x1000_0000` | UART, compatible with the 16550, input clock 1.8432 MHz |
| `0x8000_0000` | DDR4, 1 GiB |
| `0xc000_0000` | Boot memory, 32 KiB, the lower half cannot be written |

The addresses are the same as in the testbench (`sim/tb.cpp`), only the boot memory is new.

## Clocks

The oscillator of the board (100 MHz) feeds the DDR4 controller. Its user clock (300 MHz) feeds an MMCM, which makes the clock of the core. The AXI bus of
the core has 128 bits and passes into the clock of the controller through an asynchronous FIFO. The settings of the DDR4 (one x16 chip,
DDR4-2400, CL 17, CWL 12) are those of the test project of the board.

`make bit` ends with an error if a clock is not met. The bitstream is written anyway, with `MHZ=` another clock can be tried.

## Files

| Path | Content |
|------|---------|
| `fpga/Makefile`, `flow.tcl` | targets and the steps behind them |
| `fpga/rtl/` | the system without anything of a board: `lv_soc.sv` with bus, UART, PLIC, CLINT, boot memory, loader; `lvram_fpga.sv`: the memories of the core as block RAM and LUT RAM |
| `fpga/xcku5p/` | everything of this board: top level, DDR4 controller, pins, timing, bitstream |
| `fpga/boot/` | boot program and self test |
| `fpga/sim/` | `tb_soc.sv`: test of the system; `debug.S`: the program for its breakpoints and single steps |
| `fpga/run.tcl`, `load.ps1` | loaders for JTAG and UART |

Another board needs a folder like `xcku5p/` and `BOARD=`.

## What is tested

`make sim`, for 1, 2 and 4 issues: the boot program; IDCODE, halt, registers, memory access and reset over the debug port; loading over the UART;
loading over the JTAG of the FPGA while another program runs; breakpoints and single steps over the debug port;
12 resets in the middle of memory transfers; the self test with time, all
interrupts, floating point, atomic instructions and memory. The simulation has a model in place of the DDR4 and its controller, and starts at
the AXI side of the JTAG to AXI Master.

For the breakpoints and steps a debugger controls the small program `fpga/sim/debug.S`: a breakpoint in a loop, hit in two turns, with a step over
it in between; one at an instruction of 16 bits; and 22 single steps through memory, atomic, multiply, divide and floating-point instructions,
branches, a call, `ecall` with its handler, `fence.i` and `wfi`, at first with an interrupt pending, which must wait. After every stop the address and
the reason of the halt are compared, and registers at the important places. These are software breakpoints: the debugger writes `ebreak`
into the program, as GDB does by default. The core has no hardware breakpoints and no watchpoints.

Some properties of the simulator (Vivado 2024.1) need changed copies of the sources, which `flow.tcl` makes: registers without a reset
start with X instead of the 0 of an FPGA, and `WIDTH'(x)` in an `assign` statement or an `assert property` does not cut off the upper bits when
`WIDTH` is a name. Synthesis does: the netlist of the double-precision multiply-add unit gave 20,000 correct results. An `assert property`
with `and` makes the simulation slower and slower. The checks with one of the two are therefore ordinary code in the copies.

**Not tested on a board yet**: the DDR4, the JTAG to AXI Master with `make run`, the UART loader, and a debugger on J2.
