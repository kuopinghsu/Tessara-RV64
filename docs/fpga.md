# Tessara-RV64 on an FPGA

`fpga/` targets the Bochen KU5P development board (`xcku5p-ffvb676-2-i`). It provides a core with one, two or four issues,
a 32-bit DDR4 interface, UART, a JTAG debug port, a timer, an interrupt controller and a boot program. Vivado includes the
simulator and the RISC-V compiler on Windows (PowerShell) and Linux.

```powershell
cd fpga
make                    # list of the targets
make sim ISSUE=2        # test the system in the simulator of Vivado, about 5 minutes
make bit ISSUE=2        # bitstream build/xcku5p_i2/xcku5p_i2.bit;  ISSUE=1 and 4: build/xcku5p_i1/ and _i4/
make prog ISSUE=2       # load it into the FPGA over the DEBUG USB-C port
make run ISSUE=2        # load the self test over the same cable, start it, show what it prints
make run PROG=x.elf     # the same with another program; a binary needs ADDR=
```

From the main folder: `make fpga`, `fpga-sim`, `fpga-prog`, `fpga-run`, with the same options. Other options: `MHZ=` for the clock of the
core, `BTB= SQ= SB= ROB= OOO=` as for the simulator in the main Makefile, `DC=` for the size of the data cache in KiB, 16 without it, `VIVADO=` for the path of Vivado.

## Results

Earlier placement and routing results for the single-chip DDR4 target at 100 MHz (Vivado 2024.1, speed grade -1):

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

These numbers predate the addition of Zicboz, Svpbmt, Svnapot, Zfa and Sscofpmf for [RVB23](architecture.md#profile-rvb23), of Zfhmin and
pointer masking, and of the longer histories of the branch predictor.
The extensions of RVB23 add 1 to 2 % to the core logic, and the old four-issue build used 99 % of the CLBs. The four-issue build
on the Bochen target still needs placement and routing verification.

In those builds, the clock with the least slack was the 300 MHz DDR4 controller clock. A build took about 35 minutes, with 4 issues an hour, and up to 15 GB
of memory. Now and then Vivado cannot read one of its own files while it generates the DDR4 PHY; `make bit` then repeats this step.

**Data cache.** It has 16 KiB in this system at every width, also with 4 issues. A way of 4 KiB takes 2 block RAMs, with 2 and 4 issues 4 because of the
second copy, so there is enough block RAM for more:

| Block RAMs (36 Kb) of the 480 | 1 issue | 2 issues | 4 issues, smaller sizes |
|---|--:|--:|--:|
| 16 KiB | 78 | 86 | 101.5 |
| 32 KiB, `DC=32` | 86 | 102 | 117.5 |
| 64 KiB, `DC=64` | 102 | 134 | 149.5 |

The tags are in LUT RAM, and the valid, dirty and low tag bits of all lines are registers, 3,840 more with 32 KiB. With 1 issue there is room for that. With 2 and 4
issues 94 and 99 % of the CLBs are in use already. The numbers for 32 and 64 KiB are calculated from the first line; no system has been built with them.

### 4 issues

With its normal sizes the core with 4 issues is larger than the FPGA: synthesis of the core alone gave 257,621 LUTs, 119 %. `ISSUE=4`
therefore takes smaller ones: 64 instructions in the reorder buffer, 96 integer registers, 8 checkpoints, 8 entries in each integer queue
and in the FP queue, 12 in the memory queue, 16 loads, 4 entries in the store buffer, 4 miss registers and 2 evict buffers in the data cache, and
no port of their own for store addresses.
With these sizes, the earlier single-chip DDR4 target reached 100 MHz with 99 % of the CLBs in use.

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
| DEBUG USB-C | `make prog` and `make run` use the FPGA configuration JTAG port | onboard FT2232HQ |
| J7 expansion header | OpenOCD or GDB accesses the core debug module | 3.3 V JTAG adapter |

`make run` needs no debugger. It uses the *JTAG to AXI Master* of Vivado: it holds the core in reset, writes the program into the memory,
writes the start address into a register, and lets the core run. The boot program then jumps to the program, and `make run` prints a copy
of what goes to the UART until the program ends (see *Test finisher* below) or Ctrl-C is pressed.

## Connections

The DEBUG USB-C port also provides the UART through the FT2232HQ (`uart_txd` on AA13, `uart_rxd` on Y13).
Use the 3.3 V J7 signals below for the core debugger and connect the adapter ground to J7 pin 19 or 22.

| J7 pin | Schematic net | FPGA ball | Debug signal |
|--------|---------------|-----------|--------------|
| 23 | TTL_34 | D11 | TCK |
| 24 | TTL_32 | J12 | TDO |
| 25 | TTL_30 | J14 | TDI |
| 26 | TTL_28 | F13 | TMS |

CPU JTAG TRST is tied high in the FPGA. The TAP can be reset by holding TMS high for five TCK cycles.

UART: 115200 baud, 8 data bits, no parity, 1 stop bit. The core samples TCK with its own clock, so TCK must not be faster than a twentieth of it:
5 MHz with a core clock of 100 MHz. The instruction register has 5 bits, the IDCODE is `0x16464001`.

The [board timing constraints](../fpga/xcku5p/timing.xdc) budget ten core cycles for each TCK half-cycle. They assume TMS and TDI arrive
0 to 10 ns after falling TCK at the FPGA pins and reserve 10 ns of setup and 2 ns of hold for the probe sampling TDO on rising TCK.
These are integration budgets for the probe, cable, and board delays. UART and LED paths use maximum datapath delays because they have
no external sampling clock. The DDR4 IP supplies the memory interface timing, and the board constraints identify `RESET_n` as asynchronous.
Vivado lists the J7 and UART inputs under `partial_input_delay` because their paths into the synchronizers have a maximum delay and no
clock-relative hold requirement.

| LED | Meaning |
|-----|---------|
| LED1 (K10) | On when DDR4 is ready |
| LED2 (K9) | Blinks while the core runs |
| LED3 (J11) | On after a successful program exit, blinks after an error |

`make prog` restarts the system. A debugger can reset it with `ndmreset` and a program can reset it through the finisher.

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

The 100 MHz differential oscillator (T24/U24) feeds the DDR4 controller. Its 333.333 MHz user clock feeds an MMCM for the core clock.
The core's 128-bit AXI bus crosses into the DDR4 domain through an asynchronous FIFO.
The controller follows the vendor's AXI example for two x16 devices at DDR4-2666, CL 19 and CWL 14, with a 2 GiB geometry.
Tessara maps the low 1 GiB of that geometry at `0x8000_0000`. The Rev C/D schematics list lower-density devices than the
vendor manual and example. Check the fitted memory part before changing the controller geometry.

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

Hardware validation is pending for DDR4 calibration, the JTAG to AXI Master with `make run`, the UART loader, and CPU debug on J7.
