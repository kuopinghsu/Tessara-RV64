# ASIC synthesis and layout

Nangate45 with OpenRAM is the default for synthesis, placement and routing. Select ASAP7 to route with FakeRAM physical abstracts.

## Post-route power, performance and area

```bash
make ppa PLATFORM=nangate45 ISSUE=4
make ppa PLATFORM=asap7 ISSUE=4
make ppa PLATFORM=asap7 ISSUE=4 CORNER=TC
make ppa PLATFORM=asap7 ISSUE=4 CORNER=WC
```

`make ppa` defaults to Nangate45, four issues and `CORNER=TC`. `TC` selects the typical standard-cell library and `WC` selects the slow setup library. The command reads the routed OpenDB checkpoint, extracted SPEF and routed SDC, propagates the clocks, and reports setup and hold slack at the clock period in the SDC. Both corners use the same routed design. Reports go to `syn/build/ppa/<platform>/<route-directory>_<corner>/ppa.txt`.

The report includes cell and interconnect power at the routed clock, with `PPA_ACTIVITY=0.1` transitions per cycle and a duty of 0.5 by default. It also includes design area, die area and LEF macro area. SRAM power requires a Liberty view with power tables.

For Nangate45, the default `make ppa` runs the layout through detailed routing and extraction when the default checkpoint is missing. Its default clock period is 1,667 ps, nominally 600 MHz. `ROUTED=/absolute/path/to/checkpoint` selects an existing layout instead. For `CORNER=WC`, provide `NangateOpenCellLibrary_slow.lib` in `PDK/lib` or `WC_LIBDIR`. The slow cells are characterized at 0.95 V and 125 °C. A checkpoint can provide `lvram_WC.lib` for slow SRAM timing. Without that file the report uses nominal OpenRAM timing and identifies the SRAM corner as nominal. [Nangate45 slow-corner data](https://www.cs.upc.edu/~jpetit/CellRouting/nangate/Front_End/Doc/Databook/Cells/FA_X1_NangateOpenCellLibrary_slow_slow.html)

For ASAP7, `make ppa` builds a routed checkpoint when needed, targeting 1,250 ps (800 MHz). The layout flow defaults to the slow RVT cells, characterized at 0.63 V and 100 °C, for setup repair. `CORNER=TC` and `CORNER=WC` read the respective standard-cell libraries and the same extracted SPEF. The supplied physical FakeRAM Liberty models are nominal in both analyses. A separately characterized `lvram_WC.lib` in the routed directory takes precedence for WC. [ASAP7 platform](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts/tree/master/flow/platforms/asap7)

`ROUTED=/absolute/path/to/checkpoint` also accepts an existing ASAP7 layout. Include `route.odb`, `chip.spef`, `chip.sdc` and the matching SRAM Liberty (`lvram_TC.lib` or `lvram_WC.lib`). For a non-RVT layout, include the matching `stdcell_TC.lib` or `stdcell_WC.lib`. The report uses the clock period in the checkpoint's SDC.

### Routed PPA across issue widths

`python syn/common/scripts/ppa_matrix.py --wait` waits for Docker without restarting it, routes one configuration at a time, and replaces the table below with the completed TC and WC reports. The per-step logs and both corner reports go to `syn/build/routed-matrix/`.

<!-- routed-ppa:start -->

| Platform | Issue width | Target (MHz) | Corner | Setup WNS (ps) | Hold WNS (ps) | Power (mW) | Die (mm²) | Timing |
|---|---:|---:|---|---:|---:|---:|---:|---|
| nangate45 | 1 | 600 | TC | — | — | — | — | Routing incomplete |
| nangate45 | 1 | 600 | WC | — | — | — | — | Routing incomplete |
| nangate45 | 2 | 600 | TC | — | — | — | — | Routing incomplete |
| nangate45 | 2 | 600 | WC | — | — | — | — | Routing incomplete |
| nangate45 | 4 | 600 | TC | — | — | — | — | Routing incomplete |
| nangate45 | 4 | 600 | WC | — | — | — | — | Routing incomplete |
| asap7 | 1 | 800 | TC | — | — | — | — | Routing incomplete |
| asap7 | 1 | 800 | WC | — | — | — | — | Routing incomplete |
| asap7 | 2 | 800 | TC | — | — | — | — | Routing incomplete |
| asap7 | 2 | 800 | WC | — | — | — | — | Routing incomplete |
| asap7 | 4 | 800 | TC | — | — | — | — | Routing incomplete |
| asap7 | 4 | 800 | WC | — | — | — | — | Routing incomplete |

The TC and WC reports use the same routed design and extracted RC. WC uses slow standard cells. The bundled OpenRAM and physical FakeRAM views supply nominal SRAM timing. Power uses the activity assumptions above.
The PPA and step logs are under `syn/build/routed-matrix/`.

<!-- routed-ppa:end -->

The four-issue ASAP7 RVT typical-corner baseline needs 1,262.095 ps, 12.095 ps beyond the 800 MHz target. Its worst path starts at the address-generation valid register `ag_v[0]` and ends in a memory issue-queue entry. It crosses the wakeup and enqueue load-valid logic. In that path a small OAI21 drives 33 loads and contributes 159 ps, and a small NOR2 drives 57 loads and contributes 277 ps. With one and two issues, the critical path instead ends in the floating-point conversion unit at 1,177.993 ps. The historical Nangate45 layout results below use an earlier core, a 16 KiB D-cache and placement-based timing after clock-tree and path repair. [ASAP7 baseline reports](../syn/common/reports/asap7-fmax.md)

## ASAP7 synthesis and layout

Set `PDK` to the absolute path of the ORFS `flow/platforms/asap7` directory. The host default is `~/opt/asap7` or `%USERPROFILE%\opt\asap7` on Windows. The flow reads the RVT typical-corner NLDM standard-cell libraries and the FakeRAM data from `lib/NLDM`. [OpenROAD-flow-scripts ASAP7 platform](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts/tree/master/flow/platforms/asap7)

```bash
make -C syn check PLATFORM=asap7 PDK=/absolute/path/to/asap7
make -C syn synth PLATFORM=asap7 PDK=/absolute/path/to/asap7 ISSUE=4 PS=500
make pnr PLATFORM=asap7 PDK=/absolute/path/to/asap7 ISSUE=4
```

Each issue width and synthesis reference period has its own directory, such as `syn/build/asap7/synth_i4_500ps`. That report uses the logical SRAM interfaces and their timing proxies, an ideal clock, zero wire parasitics and zero external I/O delay.

ASAP7 P&R replaces those SRAM interface black boxes with mapped adapters before floorplanning. Tag masks use one 64-row FakeRAM per independently writable group. The wide arrays and the separate read/write tables use depth and width banks of the 128×64 FakeRegfile with bit write enables. The adapters register the selected read bank and preserve the core's synchronous read latency. The layout includes the area, pin access and routing blockages from the ORFS LEFs, including unused capacity introduced by banking.

The ASAP7 layout steps are `netlist floorplan place cts groute route finish`. Use `FROM=` and `TO=` to resume or stop at a checkpoint. `finish` produces `route.odb` (from detailed routing), `chip.def`, `chip.v`, `chip.spef` and `chip.sdc` under `syn/build/asap7/pnr_i4` by default. The FakeRAM LEFs are physical abstractions for P&R. They do not supply transistor layouts for fabrication, SRAM circuit sign-off or a full-chip GDS.

[ASAP7 synthesis timing results for 1, 2 and 4 issue widths](../syn/common/reports/asap7-fmax.md)

## Nangate45 layout

`syn/platforms/nangate45/pnr/pnr.sh` takes the synthesized netlist to a GDS file and checks the design rules. All tools run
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
netlist, and with 8 ways the die is higher and has more rows of memories (`h8` in `core.tcl`). No layout has been made with 8 ways. `make synth`, `make pnr` and `make compare` in the main folder do the same on all three hosts.
With bash, Python 3, a C++17 compiler and Docker installed locally, the underlying scripts also run directly:

```bash
ISSUE=2 bash syn/common/scripts/synth.sh 500 4      # clock period in ps, parallel jobs
ISSUE=2 bash syn/platforms/nangate45/pnr/pnr.sh cts route
```

| Variable | Meaning |
|----------|---------|
| `ISSUE` | 1, 2 or 4 instructions per cycle, 4 without it; picks the floorplan (`core.tcl`, `macros.tcl`) and the directories |
| `PERIOD_PS` | clock period, 1667 (600 MHz) |
| `HIGH_PS` | time the clock is high, 600 with 1 and 2 issues, 580 with 4: the memories work while it is low |
| `SYN`, `OUT` | directories of the synthesis and of the layout |
| `SRAM` | directory with the models of the memories, `syn/memory/openram/lib` |
| `PDK` | the Nangate45 platform directory of OpenROAD-flow-scripts, `~/opt/nangate` |
| `THREADS` | 8 |
| `MEM` | memory limit of a container, 10g; what does not fit goes to the swap space of Docker |
| `OPTS` | options of a single step; each script lists them at the top |

Global routing of the full chip needs about 10 GB. With less, set `MEM` to what is free: it then swaps and takes
longer. If Docker still runs out of memory, it stops the layout before any other container.

## Computers

The host needs GNU Make and a local Docker engine running Linux containers. `make -C syn tools` builds the `syn` stage of `docker/Dockerfile` and prepares the tool images.
The runner uses the local Docker socket to start Yosys, sv2v, OpenROAD and KLayout containers. `make syn-check` checks the library, SRAM macros, images and bind mounts.

| System | What to do |
|--------|------------|
| macOS | GNU Make and Docker Desktop or OrbStack. Share the project and Nangate45 paths with the engine. On Apple Silicon the sv2v image uses Docker's `linux/amd64` emulation. |
| Linux | GNU Make and Docker with access to `/var/run/docker.sock`. Use `DOCKER_SOCKET=` for a rootless engine with a different socket. On ARM the sv2v image needs `linux/amd64` emulation. |
| Windows, PowerShell or cmd | Docker Desktop and GNU Make (`winget install ezwinports.make`). Keep the project on a Windows drive and run Docker Desktop in Linux container mode. Set Docker's WSL2 memory limit in `.wslconfig` if needed, for example `memory=16GB`. |

Copy the `flow/platforms/nangate45` directory from OpenROAD-flow-scripts to `~/opt/nangate` on Linux or macOS, or `%USERPROFILE%\opt\nangate` on Windows. Use `PDK=` to select another location. Keep the project and ASIC paths free of spaces. Custom output directories outside the project must already exist so Docker can bind-mount them.

Use `SYN_NATIVE=1` on Linux, macOS or WSL2 to run the orchestration scripts on the host, for example when using a host-native `SV2V` executable. With Docker Desktop in WSL2, enable integration for the distribution.
On Windows, Ctrl-C can leave a tool container running until its step ends. `docker ps` shows those containers.

## Steps

| Step | Result |
|------|--------|
| `netlist` | the sized netlist of `lv_top`, core and memories; needs the OpenRAM macros in `syn/memory/openram/lib` |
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

`syn/platforms/nangate45/pnr/power.py` gives the power of a layout while a program runs. The activity comes from a simulation of the gates
(`GATES_ACTIVITY=file:first:cycles`, see `sim/gate/dpi.cpp`): how often each flip-flop and each gate changed, and how often each memory was read
and written. OpenROAD computes cells, wires and clock tree from it; the memories get an energy per access from `syn/memory/openram/lib/energy.txt`, which the
circuit simulation of the macros writes (`syn/memory/openram/char.py`). The result is in `power.txt` and `power.json` of the layout.

`syn/platforms/nangate45/pnr/compare.sh` then compares the netlist of the layout with the one of the synthesis: both start from
the same random states, and all flip-flops, outputs and memory inputs must agree after one cycle. It takes about 7 GB with
2 issues and 9 GB with 4. The step `limits` already writes a netlist for it, `finish` the final one.

## Memories from OpenRAM

```bash
make -C syn sram               # layouts and circuit simulations, results in syn/build/openram
make -C syn sram-status        # what is finished
make -C syn lib                # all macros finished: LEF, timing, Verilog and layouts to syn/memory/openram/lib
```

`syn/memory/openram/macros.py` lists the macros of `rtl/lv_top.sv`. Finished macros are kept, so `sram` can be repeated after an
interruption. `lib` writes nothing until all of them are complete. The result is in `syn/memory/openram/lib` and part of the repository, so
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

Synthesis starts from `rtl/lv_top.sv` and keeps the macros as black boxes with the timing of `syn/memory/openram/lib`. If `syn/memory/openram/lib` has no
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

`syn/platforms/nangate45/pnr/macros.py` and `syn/platforms/nangate45/pnr/lv_chip.sv` belong to older models of the memories, which no longer fit the ports of the core.

## Limits of the result

* The memories come from OpenRAM, an open generator for research. Each macro passes the FreePDK45 rules and the comparison of layout
  and netlist by itself. The simulation covers a few cells at one corner, without variation between transistors.
* The Nangate45 layout flow uses the typical library (1.1 V, 25 °C). The separate pre-layout PPA command can read the slow standard-cell library. The OpenRAM timing views remain at nominal voltage and temperature.
* The bus gets 40 % of the cycle outside the chip in each direction.
* Nangate45 is an open library for research. It cannot be manufactured.
