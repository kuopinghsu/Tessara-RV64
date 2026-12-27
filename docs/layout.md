# Layout in 45 nm

`syn/pnr/pnr.sh` takes the synthesized netlist to a GDS file and checks the design rules. All tools run
in Docker, without network access: OpenROAD and KLayout from the image
`ghcr.io/librelane/librelane:3.0.4`. The process is the open Nangate45 library on FreePDK45.

## Running it

```bash
make -C syn check              # is everything there that this computer needs?
make -C syn synth ISSUE=2      # netlist and timing report in syn/build/synth
make -C syn pnr ISSUE=2        # all steps, results in syn/build/pnr
make -C syn pnr ISSUE=2 FROM=cts TO=route     # only from one step to another
make -C syn compare ISSUE=2    # does the layout still have the function of the netlist?
```

`ISSUE` is 1, 2 (default) or 4. The results of the other two are in `syn/build/synth_i1`, `syn/build/pnr_i4` and so on, so the three cores do not
overwrite each other. The options `BTB=`, `SQ=`, `SB=`, `ROB=` and `OOO=` work in the same way (`synth_i4_r64`), as long as the memories
stay those of the default core; the floorplan stops if one of them has no place. `make synth`, `make pnr` and `make compare` in the main folder do the same
(not on Windows outside WSL2, where only `make -C syn` works).
The targets call `syn/synth.sh` and `syn/pnr/pnr.sh`, which also run without make:

```bash
ISSUE=4 syn/synth.sh 500 4             # clock period in ps, parallel jobs
ISSUE=4 syn/pnr/pnr.sh cts route
```

| Variable | Meaning |
|----------|---------|
| `ISSUE` | 1, 2 or 4 instructions per cycle; picks the floorplan (`core.tcl`, `macros.tcl`) and the directories |
| `PERIOD_PS` | clock period; without it 1667 for the core with 2 issues, 2000 for those with 1 and 4, which are slower in the synthesis as well |
| `HIGH_PS` | time the clock is high, 600: the memories work while it is low |
| `SYN`, `OUT` | directories of the synthesis and of the layout |
| `SRAM` | directory with the models of the memories, `syn/lib` |
| `PDK` | the Nangate45 platform directory of OpenROAD-flow-scripts, `~/opt/nangate` |
| `THREADS` | 8 |
| `MEM` | memory limit of a container, 10g; what does not fit goes to the swap space of Docker |
| `OPTS` | options of a single step; each script lists them at the top |

Global routing of the full chip needs about 10 GB. With less, set `MEM` to what is free: it then swaps and takes
longer. If Docker still runs out of memory, it stops the layout before any other container.

## Computers

The scripts need bash, make, Python 3, a C++17 compiler and Docker; everything else runs in containers, sv2v as well (image `tessara-rv64-sv2v`,
built from `syn/docker/sv2v`). `make -C syn check` looks for all of it, tries a container, and says where to get what is missing.
`make -C syn tools` gets the Docker images.

| System | What to do |
|--------|------------|
| macOS | the command line tools (`xcode-select --install`) and Docker Desktop or OrbStack |
| Linux | `apt install make g++ python3` or the same of another distribution, and Docker. The containers run as the user, so all files belong to the user; `DOCKER_USER=` changes that. On ARM, the image of sv2v needs Docker's emulation of x86 (`docker run --privileged --rm tonistiigi/binfmt --install amd64`), or `SV2V=` with a program for ARM |
| Windows, PowerShell or cmd | Docker Desktop and a `make` for Windows (`winget install ezwinports.make`), nothing else. `make -C syn ...` starts the same make in a Linux container, image `tessara-rv64-make` (`syn/docker/make`, built by itself), which starts the tool containers through Docker Desktop (`syn/windows.mk`). The Nangate45 platform goes to `%USERPROFILE%\opt\nangate`, or `PDK=` with a Windows path; `SYN`, `OUT` and `SRAM` have to lie in the project. Docker Desktop gets its memory from `.wslconfig` (`memory=16GB`). Files on a Windows drive are slower for the containers than files in WSL. Ctrl-C stops make, but a tool container that runs at that moment goes on to its end: `docker ps` shows it |
| Windows, WSL2 | a Linux distribution, and there the same as on Linux. Docker Desktop needs its WSL integration for that distribution. The project belongs into a folder of WSL such as `~/lv64`; on a Windows drive (`/mnt/c`) it runs much slower |
| Windows, Git Bash | does not work for the scripts themselves, they say so and stop; `make -C syn` from Git Bash works as from PowerShell |

`.gitattributes` keeps the Unix line ends of the scripts, also in a copy that Git for Windows has made. The path of the project must not contain spaces.
Tried so far: macOS on ARM, and Linux on ARM (Debian 12). WSL2 has not been tried, nor Linux on x86.

## Steps

| Step | Result |
|------|--------|
| `netlist` | the sized netlist of `lv_top`, core and memories; needs the OpenRAM macros in `syn/lib` |
| `floorplan` | die (`core.tcl`), memories (`macros.tcl`), power grid, pins |
| `place` | placement; the flip-flops of the two register files as arrays (`array.tcl`); reset tree |
| `opt` | clock tree, buffers for long wires, setup repair with an ideal clock |
| `cts` | clock balanced for the memories (`balance.tcl`), setup and hold repair with the real clock |
| `pull` | moves the late gates closer together (`pull.py`), then repairs again; two rounds, the better one counts |
| `limits` | earlier clock for memories with late data, moves late registers towards the memory they read, repairs outputs with too much load; checks all limits (`limits.log`) |
| `groute` | global routing |
| `route` | detailed routing, filler cells |
| `finish` | extraction of the wires, final timing (`finish.log`), DEF, SPEF, netlist |
| `gds` | GDS and a picture |
| `drc` | design rule check with the FreePDK45 rules: devices, wires, antennas; `drc.txt` |

The placement moves cells apart where an estimate finds too many wires. `OPTS="rt 0"` for the step `place` leaves that out:
6 minutes instead of 20, and a better timing for the cores with 1 and 2 issues. The options of a step are in the first lines of its file.

`syn/pnr/power.py` gives the power of a layout while a program runs. The activity comes from a simulation of the gates
(`GATES_ACTIVITY=file:first:cycles`, see `sim/gate/dpi.cpp`): how often each flip-flop and each gate changed, and how often each memory was read
and written. OpenROAD computes cells, wires and clock tree from it; the memories get an energy per access from `syn/lib/energy.txt`, which the
circuit simulation of the macros writes (`syn/openram/char.py`). The result is in `power.txt` and `power.json` of the layout.

`syn/pnr/compare.sh` then compares the netlist of the layout with the one of the synthesis: both start from
the same random states, and all flip-flops, outputs and memory inputs must agree after one cycle. It takes about 7 GB for
the default core. The step `limits` already writes a netlist for it, `finish` the final one.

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
of 10 fF; a faster clock needs a new simulation (`RUNS` in `run.sh`). The clock tree makes the high phase up to 0.06 ns longer and the low
phase shorter, so they were also simulated with 0.66 ns high. All of them work, and this margin is at least 0.08 ns. With 60 fF the outputs of the three slowest macros settle about 0.05 ns
too late for this period, so the registers have to stand close to the memories.

Synthesis starts from `rtl/lv_top.sv` and keeps the macros as black boxes with the timing of `syn/lib`. If `syn/lib` has no
OpenRAM macros, for example after a change of their ports, it uses a provisional model: macros without a finished circuit simulation then
get the times of `lvram_tage`, the smallest one. The first line of the report names them.

The layout of `lv_top` with these macros has been run up to the step `limits`, not through the routing. Worst slack and sum of all negative
slacks for a clock of 1.667 ns, with wires estimated from the placement, 2 issues:

| After | first version, without memory protection | with memory protection (16 entries) | revised core | present core |
|-------|---------------------------|-------------------------------------|---|---|
| placement | -1.182 ns | -1.838 ns / -19194 ns | -1.215 ns / -11348 ns | -1.448 ns / -11271 ns |
| `opt` | -0.069 ns / -2.5 ns | -0.130 ns / -153 ns | -0.021 ns / -1.0 ns | -0.206 ns / -84.5 ns |
| `cts` | -0.009 ns / -0.1 ns | -0.152 ns / -308 ns | -0.010 ns / 0.0 ns | -0.188 ns / -64.2 ns |
| `pull` | +0.038 ns (614 MHz) | -0.084 ns / -8.8 ns (571 MHz) | -0.003 ns (599 MHz) | -0.028 ns / -0.7 ns (590 MHz) |
| `limits` | not run | not run | +0.003 ns (601 MHz) | **+0.007 ns (602 MHz)** |
| hold, at the end | +0.031 ns | +0.030 ns | +0.034 ns | +0.030 ns |
| area with memories, use of the die | 3.808 mm², 78 % | 3.823 mm², 78 % | 3.844 mm², 78 % | 3.850 mm², 79 % |

The revised core has the corrected load queue and all fixes of the ISA review. The present core also has the later changes: the choice
of the way for a new BTB entry (`lv_bpu.sv`), a condition for lines that arrive with a bus error (`lv_icache.sv`), a second flip-flop behind each
interrupt input (`lv_csr.sv`), and in the debug module the output `dbg_clk_req` and the width of its data register (`lv_dbg.sv`). It meets 600 MHz with
7 ps to spare, which is no reserve: the routing can cost more than that. The last paths are those into the issue queues and from the memories of
the instruction cache. The debug module and the interrupts are not among them.

The placement of the present core came out worse than the one before, and most of that was repaired. What was left after `pull` came from one memory of the instruction
cache: `cts` had delayed its clock with twelve buffers, so its data were late while its address had 0.11 ns to spare. Since then the step
`limits` takes such buffers out again. Without that it ended at -0.017 ns (594 MHz). Differences of this size between two layouts say
nothing about the RTL.

The step `limits` was added with the revised core. Before it, 79 outputs drove more than the library
allows, the worst one 1.5 times as much; the older layouts have not been checked for this. The options `ROB=` and `OOO=` came
later and do not change the default core. The cores with 1 and 4 issues have floorplans of their own, which have not been taken through
all of these steps yet.

![Floorplan and placement of the 2-issue core](floorplan.png)

The picture shows this layout: left the memories and pins, right every standard cell in the colour of its unit.

The netlist of this layout agrees with the one of the synthesis: 84,668 flip-flops and 3,788 outputs in 320,000 random states.
It was made before the cache-block operations (Zicbom) were added, and has not been repeated. They add 43 flip-flops, and the synthesis
finds no slower path with them.

Global routing of the first version did not find room for all wires, and then ran out of memory. The estimate
after placement is about the same for both versions, so a layout that can be routed needs a larger die or fewer wires.

`syn/pnr/macros.py` and `syn/pnr/lv_chip.sv` belong to older models of the memories, which no longer fit the ports of the core.

## Limits of the result

* The memories come from OpenRAM, an open generator for research. Each macro passes the FreePDK45 rules and the comparison of layout
  and netlist by itself. The simulation covers a few cells at one corner, without variation between transistors.
* The platform brings only the typical corner of the library (1.1 V, 25 °C). A product is signed off at slow and
  fast corners as well, and with a margin for clock jitter and variation.
* The bus gets 40 % of the cycle outside the chip in each direction.
* Nangate45 is an open library for research. It cannot be manufactured.
