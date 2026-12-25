# Layout in 45 nm

`syn/pnr/pnr.sh` takes the synthesized netlist to a GDS file and checks the design rules. All tools run
in Docker, without network access: OpenROAD and KLayout from the image
`ghcr.io/librelane/librelane:3.0.4`. The process is the open Nangate45 library on FreePDK45.

## Running it

```bash
syn/synth.sh 500 4             # netlist in syn/build/synth
syn/pnr/pnr.sh                 # all steps, results in syn/build/pnr
syn/pnr/pnr.sh cts route       # only from one step to another
```

| Variable | Meaning |
|----------|---------|
| `PERIOD_PS` | clock period, 1667 |
| `HIGH_PS` | time the clock is high, 600: the memories work while it is low |
| `SYN`, `OUT` | directories of the synthesis and of the layout |
| `SRAM` | directory with the models of the memories, `syn/lib` |
| `PDK` | the Nangate45 platform directory of OpenROAD-flow-scripts, `~/opt/nangate` |
| `THREADS` | 8 |
| `MEM` | memory limit of a container, 10g; what does not fit goes to the swap space of Docker |
| `OPTS` | options of a single step; each script lists them at the top |

Global routing of the full chip needs about 10 GB. With less, set `MEM` to what is free: it then swaps and takes
longer. If Docker still runs out of memory, it stops the layout before any other container.

## Steps

| Step | Result |
|------|--------|
| `netlist` | the sized netlist of `lv_top`, core and memories; needs the OpenRAM macros in `syn/lib` |
| `floorplan` | die, memories (`macros.tcl`), power grid, pins |
| `place` | placement; the flip-flops of the two register files as arrays (`array.tcl`); reset tree |
| `opt` | clock tree, buffers for long wires, setup repair with an ideal clock |
| `cts` | clock balanced for the memories (`balance.tcl`), setup and hold repair with the real clock |
| `groute` | global routing |
| `route` | detailed routing, filler cells |
| `finish` | extraction of the wires, final timing (`finish.log`), DEF, SPEF, netlist |
| `gds` | GDS and a picture |
| `drc` | design rule check with the FreePDK45 rules: devices, wires, antennas; `drc.txt` |

`syn/pnr/compare.sh` then compares the netlist of the layout with the one of the synthesis: both start from
the same random states, and all flip-flops, outputs and memory inputs must agree after one cycle.

## Memories from OpenRAM

```bash
make -C syn sram               # layouts and circuit simulations, results in syn/build/openram
make -C syn sram-status        # what is finished
make -C syn lib                # all macros finished: LEF, timing, Verilog and layouts to syn/lib
```

`syn/openram/macros.py` lists the macros of `rtl/lv_top.sv`. Finished macros are kept, so `sram` can be repeated after an
interruption. `lib` writes nothing until all of them are complete. The result is in `syn/lib` and part of the repository, so
OpenRAM has to run again only after a change of the macros.

The scripts change a copy of OpenRAM before they use it (`hook.sh`); the installed tree stays as it is:

* `fast.py` makes the router faster. The layout stays the same, polygon by polygon; `check.sh` compares it on small macros.
* `circuit.py` corrects the write enable. The pulse of OpenRAM lasts about 0.15 ns, too short to write a cell at any clock.
  It also gives the column decoder of macros with 16 words per row the space it needs.
* via2 gets 70 nm, as the design rules demand. OpenRAM draws it with 65 nm.

The timing comes from circuit simulations of the first and the last row and data bit (`char.py`), because the delays OpenRAM
calculates itself are far too short. Word lines, bit lines and enable signals have the resistance or capacitance of their wires, other
wires inside the macro have none. Typical corner, 1.1 V, 25 °C.

**Clock.** The macros precharge their bit lines while the clock is high, and start to read or write with the falling edge.
The slowest one, `lvram_btb`, needs 0.95 ns from there. With equal halves the memories would need a period of about 2 ns. The clock of
`lv_top` is therefore high for 0.6 ns only, at any period; the flip-flops use the rising edge alone. It must not be much shorter: the
macros have to forget the previous cycle while the clock is high. With 0.5 ns `lvram_bht` started its sense amplifiers too early and
read wrong data. `char.py` prints this margin for every macro. It is smallest, 0.02 ns, in `lvram_btb` and `lvram_bht` for the first read
after power-up, and at least 0.13 ns after that. All macros were simulated with a period of 1.667 ns, 0.6 ns high and a load
of 10 fF; a faster clock needs a new simulation (`RUNS` in `run.sh`). With 60 fF the outputs of the three slowest macros settle about 0.05 ns
too late for this period, so the registers have to stand close to the memories.

Synthesis starts from `rtl/lv_top.sv` and keeps the macros as black boxes with the timing of `syn/lib`. If `syn/lib` has no
OpenRAM macros, for example after a change of their ports, it uses a provisional model: macros without a finished circuit simulation then
get the times of `lvram_tage`, the smallest one. The first line of the report names them.

The layout of `lv_top` with these macros has not been run to the end yet. `syn/pnr/macros.py` and `syn/pnr/lv_chip.sv` belong to older
models of the memories, which no longer fit the ports of the core.

## Limits of the result

* The memories come from OpenRAM, an open generator for research. Each macro passes the FreePDK45 rules and the comparison of layout
  and netlist by itself. The simulation covers a few cells at one corner, without variation between transistors.
* The platform brings only the typical corner of the library (1.1 V, 25 °C). A product is signed off at slow and
  fast corners as well, and with a margin for clock jitter and variation.
* The bus gets 40 % of the cycle outside the chip in each direction.
* Nangate45 is an open library for research. It cannot be manufactured.
