# Layout in 45 nm

`syn/pnr/pnr.sh` takes the synthesized netlist to a GDS file and checks the design rules. All tools run
in Docker, without network access: OpenROAD and KLayout from the image
`ghcr.io/librelane/librelane:3.0.4`. The process is the open Nangate45 library on FreePDK45.

## Running it

```bash
make -C syn check              # is everything there that this computer needs?
make -C syn synth ISSUE=4      # netlist and timing report in syn/build/synth_i4
make -C syn pnr ISSUE=4        # all steps, results in syn/build/pnr_i4
make -C syn pnr ISSUE=4 FROM=cts TO=route     # only from one step to another
make -C syn compare ISSUE=4    # does the layout still have the function of the netlist?
```

`ISSUE` is 1, 2 or 4 (default) and part of the names of the results, `syn/build/synth_i1`, `syn/build/pnr_i2` and so on, so the three cores do not
overwrite each other. The options `BTB=`, `SQ=`, `SB=`, `ROB=`, `OOO=` and `DC=` work in the same way (`synth_i4_r64`), as long as the memories
stay those of the default sizes; the floorplan stops if one of them has no place. Only the data cache may have 16 or 32 KiB: the floorplan counts its ways in the
netlist, and with 8 ways the die is higher and has more rows of memories (`h8` in `core.tcl`). No layout has been made with 8 ways. `make synth`, `make pnr` and `make compare` in the main folder do the same
(not on Windows outside WSL2, where only `make -C syn` works).
The targets call `syn/synth.sh` and `syn/pnr/pnr.sh`, which also run without make:

```bash
ISSUE=2 syn/synth.sh 500 4             # clock period in ps, parallel jobs
ISSUE=2 syn/pnr/pnr.sh cts route
```

| Variable | Meaning |
|----------|---------|
| `ISSUE` | 1, 2 or 4 instructions per cycle, 4 without it; picks the floorplan (`core.tcl`, `macros.tcl`) and the directories |
| `PERIOD_PS` | clock period, 1667 (600 MHz) |
| `HIGH_PS` | time the clock is high, 600 with 1 and 2 issues, 580 with 4: the memories work while it is low |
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
| `opt` | clock tree, buffers for long wires; moves the late gates closer together, up to two rounds; setup repair with an ideal clock |
| `cts` | clock balanced for the memories (`balance.tcl`), setup and hold repair with the real clock |
| `pull` | moves the late gates closer together (`pull.py`), then repairs again; two rounds, the better one counts |
| `limits` | earlier clock for memories with late data, later clock for late registers with time to spare behind them, moves late registers towards the memory they read, repairs outputs with too much load; checks all limits (`limits.log`). It aims at 20 ps to spare (`margin`) |
| `groute` | global routing |
| `route` | detailed routing, filler cells |
| `finish` | extraction of the wires, final timing (`finish.log`), DEF, SPEF, netlist |
| `gds` | GDS and a picture |
| `drc` | design rule check with the FreePDK45 rules: devices, wires, antennas; `drc.txt` |

The placement looks for the shortest wires, 6 minutes with 1 issue and 11 with 4. `OPTS="rt 1"` for the step `place` also moves cells apart where an
estimate finds too many wires, which takes longer and gives a worse timing. If the wires grow to several times their length during the placement,
smaller steps help (`phi`, 1.03 by default). The options of a step are in the first lines of its file.

`syn/pnr/power.py` gives the power of a layout while a program runs. The activity comes from a simulation of the gates
(`GATES_ACTIVITY=file:first:cycles`, see `sim/gate/dpi.cpp`): how often each flip-flop and each gate changed, and how often each memory was read
and written. OpenROAD computes cells, wires and clock tree from it; the memories get an energy per access from `syn/lib/energy.txt`, which the
circuit simulation of the macros writes (`syn/openram/char.py`). The result is in `power.txt` and `power.json` of the layout.

`syn/pnr/compare.sh` then compares the netlist of the layout with the one of the synthesis: both start from
the same random states, and all flip-flops, outputs and memory inputs must agree after one cycle. It takes about 7 GB with
2 issues and 9 GB with 4. The step `limits` already writes a netlist for it, `finish` the final one.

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
`lv_top` is therefore high for 0.6 ns only (0.58 ns with 4 issues), at any period; the flip-flops use the rising edge alone. It must not be much shorter: the
macros have to forget the previous cycle while the clock is high. With 0.5 ns `lvram_bht` started its sense amplifiers too early and
read wrong data. `char.py` prints this margin for every macro. It is smallest, 0.02 ns, in `lvram_btb` and `lvram_bht` for the first read
after power-up, and at least 0.13 ns after that. All macros were simulated with a period of 1.667 ns, 0.6 ns high and a load
of 10 fF; a faster clock needs a new simulation (`RUNS` in `run.sh`). The clock tree makes the high phase longer and the low
phase shorter, by up to 0.05 ns with 1 and 2 issues and up to 0.07 ns with 4 issues, so that 0.61 to 0.65 ns arrive at the macros; the step `limits` checks this for each of them.
They were also simulated with 0.66 ns high. All of them work, and this margin is at least 0.08 ns. With 60 fF the outputs of the three slowest macros settle about 0.05 ns
too late for this period, so the registers have to stand close to the memories.

Synthesis starts from `rtl/lv_top.sv` and keeps the macros as black boxes with the timing of `syn/lib`. If `syn/lib` has no
OpenRAM macros, for example after a change of their ports, it uses a provisional model: macros without a finished circuit simulation then
get the times of `lvram_tage`, the smallest one. The first line of the report names them.

The layout of `lv_top` with these macros has been run up to the step `limits`, not through the routing. All layouts have a data cache of 16 KiB; for 4 issues
that is `DC=16`, because the default there is 32 KiB. They are from before Zicboz, Svpbmt, Svnapot, Zfa, Zfhmin, pointer masking and Sscofpmf were added, and from before
the branch predictor got longer histories (with 4 issues 12 instead of 8 macros for its tables). Without Zfhmin, pointer masking and the predictor, which
have not been measured, these make the logic 1 to 2 % larger, and in the synthesis the clock has not become slower ([benchmarks.md](benchmarks.md#clock-and-area)).
Worst slack and sum of all negative slacks for a clock of 1.667 ns, with wires estimated from the placement:

| After | 1 issue | 2 issues | 4 issues |
|---|---|---|---|
| `place` | -1.360 ns / -1,392 ns | -1.191 ns / -3,261 ns | -2.446 ns / -7,993 ns |
| `opt`: wires buffered | -0.319 ns / -103 ns | -0.220 ns / -67.4 ns | -0.353 ns / -191 ns |
| `opt`: late gates moved | -0.162 ns / -5.5 ns | -0.203 ns / -22.7 ns | -0.372 ns / -127 ns |
| `opt`: setup repaired | -0.064 ns / -1.6 ns | +0.001 ns | -0.018 ns / -0.1 ns |
| `cts` | -0.016 ns / -0.1 ns | +0.042 ns | -0.045 ns / -0.1 ns |
| `pull` | worse, not used | +0.054 ns | worse, not used |
| `limits` | **+0.034 ns (612 MHz)** | **+0.054 ns (620 MHz)** | **+0.021 ns (608 MHz)** |
| hold, at the end | +0.030 ns | +0.031 ns | +0.031 ns |
| outputs with too much load before and after `limits` | 103, 0 | 195, 0 | 375, 0 |
| area with memories, use of the die | 2.98 mm², 79 % | 3.80 mm², 78 % | 5.76 mm², 69 % |
| wires after `place`, sum of the half perimeters | 12.7 m | 18.6 m | 36.4 m |
| die | 3.88 mm² | 5.00 mm² | 8.49 mm² |

All three cores meet 600 MHz. The reserve is small, 34, 54 and 21 ps with 1, 2 and 4 issues, and the routing can cost more than that. What was left at the end:

* **1 issue:** the output registers of the data cache memories. There is no gate between memory and register, only the wire, so the setup repair cannot help.
  The step `cts` gives these memories an earlier clock, and `limits` moved the last 19 registers towards them.
* **4 issues:** two registers of the instruction cache, which tell whether a fetch needs a line that is on its way from the memory. They get the clock a little
  later, because the paths behind them have 0.3 ns to spare. For the reserve, `limits` does the same with other registers that have less than 20 ps.

The layout with 1 issue was made with `OPTS="margin 0.03"` for the step `limits`. With the defaults of all steps it ends at +0.020 ns (607 MHz), after 32 minutes.

The step `pull` helped with 2 issues only. Where one path is left, it moves gates of paths that were just in time, and those get late instead.

![Floorplan and placement of the cores with 1, 2 and 4 issues](floorplan.png)

The picture shows these layouts at one scale: every standard cell as a dot in the colour of its unit, the memories as boxes.

The netlists of the layouts agree with those of the synthesis of the same RTL: 65,979, 84,703 and 115,488 flip-flops with 1, 2 and 4 issues and all outputs, in 64,000 random
states each.

Global routing of the first version of the 2-issue core did not find room for all wires, and then ran out of memory. It has not been tried again. The wires have
become shorter since, 18.6 m after the placement instead of more than 21 m, but a layout that can be routed will probably need a larger die.

`syn/pnr/macros.py` and `syn/pnr/lv_chip.sv` belong to older models of the memories, which no longer fit the ports of the core.

## Limits of the result

* The memories come from OpenRAM, an open generator for research. Each macro passes the FreePDK45 rules and the comparison of layout
  and netlist by itself. The simulation covers a few cells at one corner, without variation between transistors.
* The platform brings only the typical corner of the library (1.1 V, 25 °C). A product is signed off at slow and
  fast corners as well, and with a margin for clock jitter and variation.
* The bus gets 40 % of the cycle outside the chip in each direction.
* Nangate45 is an open library for research. It cannot be manufactured.
