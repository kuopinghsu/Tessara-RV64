# RTL waveform debug guide

## Capture a waveform

Run from the repository root. Replace `program.elf` with a path relative to the repository. The Windows Makefile runs the simulator in Docker, so keep input and output files under the repository.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --wave build/debug-run.fst --wave-to 5000 --kanata build/debug-run.kanata --log build/debug-run.commit program.elf"
```

Open `build/debug-run.fst` in [Surfer](https://app.surfer-project.org/) and `build/debug-run.kanata` in Konata 1.2.0. The web viewer loads an FST from its file picker. To add the default signal list, run `surfer build/debug-run.fst -c docs/debug-waveforms.sucl`. In the web viewer, load the FST, then run `run_command_file_from_url` with a URL that serves [`debug-waveforms.sucl`](debug-waveforms.sucl). The same list is also available as the optional [GTKWave save file](debug-waveforms.gtkw): `gtkwave build/debug-run.fst docs/debug-waveforms.gtkw`.

`--wave-from A --wave-to B` records cycles `A <= C < B`. The simulation and Kanata trace continue beyond the capture window. Use `--log-from` and `--log-to` to limit the commit log independently. For a quick waveform without a separate ELF, run `make sim-smoke WAVE=1`. It writes `build/tests/fence_csr.fst` on Linux and `build/docker-sim/tests/fence_csr.fst` on Windows.

The signal names below target the default four-wide Verilator build. The tables also list signals for deeper investigation. In the FST tree, start at `TOP.tb_top`. Core signals are under `TOP.tb_top.dut`, abbreviated below as `dut`. For `TOP=1`, look for the core under `TOP.tb_top.u_top.u_core`. Other configurations can change widths and port counts, so add the corresponding signals from the tree.

The tables use `i` for a retire or dispatch slot, `p` for a memory port, `q` for a queue entry, and `e` for a write-buffer or miss entry. Surfer can show packed SystemVerilog arrays and structures as a single bus. Slot 0 is at the least significant end of the packed bus. To add one array element, use Surfer's index syntax, such as `lq_st.[0]`. The screenshots show that unique name. Use the types in the RTL to expand fields such as `rd.valid` or `m4[p].rob`.

## Worked example of a load from fetch to retirement

The example loads the value `7` from `0x80002000` into `a1` (`x11`). The load instruction is `ld a1, 0(s0)` at PC `0x80000008`, with encoding `0x00043583`. Build the [example program](examples/trace-load.S) with the RISC-V bare-metal compiler on your path.

```sh
mkdir -p build
riscv64-unknown-elf-gcc -march=rv64gc -mabi=lp64d -nostdlib -static -T sw/stress/link.ld docs/examples/trace-load.S -o build/trace-load.elf
```

On Windows, use the compiler in the simulator image from PowerShell.

```powershell
make sim-image
docker run --rm --mount "type=bind,src=$($PWD.Path),dst=/work" tessara-rv64-sim bash -lc 'mkdir -p build && riscv64-unknown-elf-gcc -march=rv64gc -mabi=lp64d -nostdlib -static -T sw/stress/link.ld docs/examples/trace-load.S -o build/trace-load.elf'
```

On either platform, capture both views in the same four-wide run with the fixed 60-cycle memory latency.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --wave build/trace-load.fst --kanata build/trace-load.kanata --log build/trace-load.commit build/trace-load.elf"
```

Open `build/trace-load.fst` in Surfer. Display buses in hexadecimal. Add `dut.ds`, `dut.u_lsu.m1`, `dut.u_lsu.m2`, and the queue fields `lq_rob[0]`, `lq_id[0]`, and `lq_pa[0]` from the signal tree. Place the cursor at the times below. For this capture, cycle `C` starts at `10*C` ps and the rising edge is at `10*C+5` ps. Open `build/trace-load.kanata` in Konata and locate the row labeled `0000000080000008: 00043583  ld a1, 0(s0)`. It has row ID `2` in this run. Leave **Hide flushed ops** unchecked, and enter `j 2` in **Search** to jump to that row.

| Cycle (Surfer time) | What to follow in Surfer | What to look for in Konata |
| --- | --- | --- |
| 1–3 (10–30 ps) | At cycle 1, `f0_fire=1` and `f0_pc=0x80000000`. Follow that block through `f1_rd`/`f1_pc` and `f2_v`/`f2_pc`. The load is eight bytes into the block, so its instruction PC appears later at decode. | `F0`, `F1`, and `F2` on the load's row. It inherits these timestamps from its fetch block. |
| 68–70 (680–700 ps) | At 68, `ic_hit=1` and `push_v=1`. At 70, `b_v[2]=1`, `b_pc[119:80]=0x80000008`, and `b_raw[95:64]=0x00043583`. Those slices select decode slot 2. | `F2:ICMISS` spans cycles 4–67, followed by F2 at 68, IB at 69, and D at 70. |
| 72 (720 ps) | `dp_go[2]=1` qualifies dispatch slot 2. `ds[1385:1346]` is that slot's PC. `dp_rob[23:16]=0x02` gives its full ROB tag, and `dp_lq[17:12]=0` gives its load queue tag. | `DS` at 72, then `IS` at 73 after the dispatch edge. |
| 75–80 (750–800 ps) | `sm_v[0]=1` and `sm_r[7:0]=0x02` at 75 issue the load through port 0. Follow ROB tag `0x02` through `m1`–`m4`. For port 0, bit `181` is valid, bits `[177:170]` hold the ROB tag, and bits `[169:165]` hold the load queue index. `m4_miss[0]=1` at 80. | `RR:L0` starts at 76, then M1 through M4 occupy cycles 77–80. |
| 81–144 (810–1440 ps) | `lq_rob[0]=0x02` and `lq_st[0]=4` identify the waiting load. It needs beat 0 of miss entry 0 for address `0x80002000`. At 144, bit 0 of `ms_beat` and `le[0]` are high. | `DCMISS` starts at 81 and ends at 144, when the beat becomes available. |
| 147–150 (1470–1500 ps) | The same ROB tag reappears in M1 at 147. Check `u_dc.m3_hit[0]=1` at 149 and `cp_ld_v[0]=1` at 150. | A second M1–M4 sequence on the same row records the load replay. |
| 151 (1510 ps) | `rob_head=0x02` and `c_v[0]=1`. The retire slot shows `c_pc[0]=0x80000008` and `c_inst[0]=0x00043583`. With `c_rdv[0]=1` and `c_fp[0]=0`, `c_rd[0]=11` and `c_wd[0]=7` confirm the write to `a1`. | `C` at 151 and retirement at 152. |

The final record for row 2 is `R 2 2 0` in the raw Kanata file, with tabs between fields. The last field is the flush flag. A value of `0` means the instruction retired. The corresponding commit-log record is `151 3 0000000080000008 00043583 x11 0000000000000007`. The log records the commit at the rising edge of cycle 151, and Kanata closes the row at the next cycle boundary. Match dynamic instances using the PC and retirement edge in both views. The Kanata row ID and the hardware ROB tag are independently assigned.

### Viewer snapshots of the load replay

![Surfer showing the M4 miss pulse, the LS_MSHR wait, fill beats, replay completion, and the retirement-valid pulse at 1510 ps](images/surfer-load.png)

In Surfer, start at the `m4_miss[0]` pulse near 800 ps. Load-queue entry 0 stays in `LS_MSHR` while it waits for its fill beat. When the beat arrives, `le[0]` makes the load eligible to replay. The entry returns to `LS_PIPE`, then `cp_ld_v[0]` marks completion. The cursor at 1510 ps shows `c_v[0]=1` for the load at PC `0x80000008`.

![Konata showing row 2 with its first M4, DCMISS interval, replayed M1 through M4, and final C stage](images/konata-load.png)

In Konata, follow row 2 (`ld a1, 0(s0)`). The `DCMISS` band starts at cycle 81 and ends at 144. After three cycles waiting to replay, the row shows a second M1–M4 sequence at 147–150, followed by `C` at 151 and retirement at the right edge of that cell, cycle 152.

## Worked example of I-cache and D-cache refills

Open `build/trace-load.fst` in [Surfer](https://app.surfer-project.org/) and `build/trace-load.kanata` in Konata. Both files come from the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement). Find row 2, `ld a1, 0(s0)` at PC `0x80000008`. Its instruction comes from fetch block `0x80000000`, and its data comes from physical address `0x80002000`. Cycle `C` starts at `10*C` ps in the waveform. Read each AXI handshake at the rising edge, 5 ps into that cycle.

In Surfer, add `arvalid`, `arready`, `araddr`, `arid`, `rvalid`, `rready`, `rid`, and `rlast` from `TOP.tb_top`. Find a request where `arvalid` and `arready` are both high, then follow its ID on `rid` when `rvalid` and `rready` are both high. On an accepted response beat, `rlast` marks the final beat for that ID.

### I-cache refill for the fetch block

1. Add `f2_pc`, `f2_look`, `ic_wait`, `ic_hit`, and `push_v` from `dut.u_fe`. At cycle 3, F2 looks up block `0x80000000`, with `ic_wait=1` and `ic_hit=0`. Konata records the lookup as `F2` at 3 and starts `F2:ICMISS` at 4.
2. At cycle 5, the bus accepts a read for the block with `arid=5`. Follow ID 5 through response beats at cycles 65–68. The request with ID 4 at cycle 8 belongs to block `0x80000040`.
3. At cycle 68, the final beat for ID 5 is accepted and the fetch block can advance. Check `ic_wait=0`, `ic_hit=1`, and `push_v=1`. On row 2, `F2:ICMISS` covers cycles **4–67**. The row returns to `F2` at 68 and enters `IB` at 69.

![Surfer showing the initial fetch request, return beats for AXI ID 5, and the instruction cache wait clearing](images/surfer-icache.png)

![Konata showing row 2 across F2:ICMISS and the transition back to F2 and into IB](images/konata-icache.png)

### D-cache refill and load replay

1. Add `m4_miss`, `lq_st[0]`, `lq_id[0]`, `lq_pa[0]`, `ms_beat`, `le`, and `cp_ld_v` from `dut.u_lsu`. The load pulses `m4_miss[0]` at cycle 80. At 81, load-queue entry 0 enters `LS_MSHR` with `lq_id[0]=0` and `lq_pa[0]=0x80002000`. Konata starts `DCMISS` at 81.
2. At cycle 82, the bus accepts a read for `0x80002000` with `arid=0`. Look for `rid=0` on the four accepted response beats at cycles 142–145. This load needs beat 0 of miss entry 0. At 144, `ms_beat[0]` shows that beat available and `le[0]` marks the load eligible for replay.
3. On row 2, `DCMISS` covers cycles **81–143**. It ends at 144, one cycle before AXI `rlast` at 145. The same load reenters M1 at 147 and completes at 150 with `cp_ld_v[0]=1`. Follow the second M1–M4 sequence on row 2 to `C` at 151.

![Surfer showing the load entering LS_MSHR, the AXI ID 0 request and response, and replay eligibility before the last response beat](images/surfer-dcache.png)

![Konata showing row 2 with DCMISS between its first M4 and the replayed M1–M4 sequence](images/konata-load.png)

## Worked example of a physical-register dependency

Reuse `build/trace-load.fst` and `build/trace-load.kanata` from the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement). The producer is `ld a1, 0(s0)` at PC `0x80000008` (Kanata row 2). Its consumer is `addi a0, a1, -6` at PC `0x8000000c` (row 3). The load allocates integer physical register `0x22` for `a1`, and the add reads that same tag as its first source.

In Surfer, add `dut.ds`, `dut.r_v`, `dut.r_r`, `dut.r_t`, `dut.e_v`, `dut.e_r`, `dut.e_a`, `dut.x_ok`, `dut.xi`, and `dut.wbi` from the signal tree. Display the packed buses in hexadecimal and place the cursor at the start of each cycle below. In the default four-wide build, each source tag has the register-bank bit in bit 7 and the physical index in bits 6–0. To construct a destination tag, use `lrdfp[i]` as the bank bit and the slot's seven-bit `lpd` field as the index, qualified by `dp_go[i]` and `lrdv[i]`.

| Cycle (Surfer time) | What to follow in Surfer | Matching evidence in Konata |
| --- | --- | --- |
| 72 (720 ps) | `dp_go[2]` and `dp_go[3]` qualify both dispatch slots. Use the PCs in `ds[1385:1346]` and `ds[1847:1808]` to identify the load and add. The load has ROB tag `0x02`, `lrdv[2]=1`, `lrdfp[2]=0`, and `lpd[20:14]=0x22`. The add has ROB tag `0x03` and `t1[31:24]=0x22`. This is the equality that connects the two instructions. | Both rows are in DS at 72. At 73, the add enters IS and the trace emits `W 3 2 0`, an arrow from load row 2 to add row 3. |
| 79–81 (790–810 ps) | On integer port 2 at 79, `r_v[2]=1`, `r_r[23:16]=0x03`, and `r_t[39:32]=0x22`. This is the add's speculative register read. At 80, the load reports `m4_miss[0]=1` and the add's `x_ok[2]=0` cancels its execution result. | The add enters `RR:I2` at 79 and returns to IS at 81. The original dependency stays attached to the same rows. |
| 149–150 (1490–1500 ps) | At 149, the add is back in RR on port 2 with source tag `0x22`. The load's M3 bypass on `xi` has valid bit `[359]=1`, tag `[358:352]=0x22`, and data `[351:288]=7`. At 150, the same fields in `wbi` carry the load's physical writeback. The add is valid in EX (`e_v[2]=1`, `e_r[23:16]=0x03`), with operand `e_a[191:128]=7` and `x_ok[2]=1`. | The load is in M3 at 149 and M4 at 150. The add enters `RR:I2` again at 149 and EX at 150. |
| 151–152 (1510–1520 ps) | At 151, retirement slot 0 has the load PC and writes `x11=7`. At 152, slot 0 has the add PC and writes `x10=1`. | Row 2 retires at 152 and row 3 at 153. The commit log records the corresponding cycles 151 and 152. |

The raw record `W 3 2 0` stores the consumer row first, then the producer row, then type `0` for a register dependency. The physical tag `0x22` is a waveform value. When debugging a later instruction, match its source to the latest live writer of the full tag at dispatch. A later allocation can reuse the physical index, and integer and FP tags use separate banks.

![Surfer at 1490 ps showing physical tag 0x22 in the load's r3_p and the add's packed r_t](images/surfer-register.png)

At 1490 ps, the load's bypass destination `r3_p` shows `0022`, and the add's source slice `r_t[39:32]` contains `22`. The bypass carries the value `7`.

![Konata showing the gold register dependency arrow from load row 2 to add row 3](images/konata-register.png)

The patched Konata viewer draws the gold arrow from the load's completing M4 to the add's EX at cycle 150. The trace first records that dependency at dispatch as `W 3 2 0` in cycle 73. Use the [viewer setup below](#viewer-snapshots-of-the-forwarding-run) and open `build/trace-load.kanata`.

## Worked example of store-to-load forwarding

In this run, `sd a2, 0(s0)` at PC `0x80000018` stores `42` to `0x80002000`. The next instruction, `ld a1, 0(s0)` at PC `0x8000001c`, reads all eight bytes from the store queue while the store is still uncommitted. An older division keeps the store in the queue long enough to see this. To build the [forwarding example](examples/trace-forward.S), use either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), replacing `docs/examples/trace-load.S` with `docs/examples/trace-forward.S` and `build/trace-load.elf` with `build/trace-forward.elf`.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --wave build/trace-forward.fst --kanata build/trace-forward.kanata --log build/trace-forward.commit build/trace-forward.elf"
```

Open `build/trace-forward.fst` in Surfer and `build/trace-forward.kanata` in Kanata. Find the store row at PC `0x80000018` (row `6`) and the load row at `0x8000001c` (row `7`). In Surfer, add `dut.ds` and the LSU signals `sq_rob[0]`, `sq_dat[0]`, `sq_cm`, `m3_dw`, and `m4_fwd` from the signal tree. Place the cursor at the times below, as in the load walkthrough.

| Cycle (Surfer time) | What to check in Surfer | Matching evidence in Konata |
| --- | --- | --- |
| 71–73 (710–730 ps) | At 71 the two PCs are valid in decode slots 2 and 3. At 73, `dp_go[2]` and `dp_go[3]` qualify dispatch. The store PC is in `ds[1385:1346]`, with ROB tag `0x06` in `dp_rob[23:16]` and SQ tag `0` in `dp_sq[14:10]`. The load PC is in `ds[1847:1808]`, with ROB tag `0x07` in `dp_rob[31:24]`. | Both rows move from D at 71 to DS at 73 and IS at 74. |
| 75–80 (750–800 ps) | At 75, `sm_v=0x5` grants ports 2 and 0. `sm_r[23:16]=0x06` identifies the store on the store-address port and `sm_r[7:0]=0x07` identifies the load on port 0. In the load's first M4, `m4_cfl[0]=1` and `cp_ld_v[0]=0`. The store's M4 physical address is `m4_pa[119:80]=0x80002000`. | At 76 the store enters `RR:SA` and the load enters `RR:L0`. The load's first M4 ends without a forwarding arrow. |
| 85–86 (850–860 ps) | During replay, `sf_v[0]=1` and `sf_ix[3:0]=0` at 85 select SQ entry 0. At 86, `m3_sfo[15:0]=0x0001` and `m3_fwd[0]=1` confirm that selection for load ROB `0x07`. `sq_v[0]=1`, `sq_cm[0]=0`, and `sq_rob[0]=0x06` identify the uncommitted producer. The load's `m3_pa[39:0]` is `0x80002000`, and `m3_dw[63:0]` matches `sq_dat[0]=0x2a`. | Row 7 is in its second M2 at 85 and second M3 at 86. |
| 87 (870 ps) | In M4, port 0 still has load ROB `0x07`. Both `m4_fwd[0]` and `cp_ld_v[0]` are high, confirming completion with forwarded data. | On row 7's M4, the forwarding dependency points from store row 6 to load row 7. The raw trace record is `W 7 6 1`. |
| 116 (1160 ps) | `c_v[1]` and `c_v[2]` qualify the retiring store and load PCs. The load writes register `c_rd[2]=11` with `c_wd[2]=0x2a`. | Both rows retire at cycle 117. The commit log places both PCs at cycle 116. |

Read the raw `W` record as consumer ID, producer ID, and dependency type. The type `1` record is emitted when the load completes in M4. The earlier `W 7 1 0` on the same load is its type `0` register dependency for the address operand `s0`.

### Viewer snapshots of the forwarding run

![Surfer waveform at 860 ps showing the store-queue selection in M3 and the following M4 forwarding and completion pulses](images/surfer-forwarding.png)

In [Surfer](https://app.surfer-project.org/), the cursor is at 860 ps (cycle 86). `m3_sfo` selects SQ entry 0, whose ROB tag is `06` and whose data is `2a` in hexadecimal. The following `m4_fwd` and `cp_ld_v` pulses mark the load's completion.

![Konata 1.2.0 with a cyan arrow from store row 6 to load row 7 at the load's second M4](images/konata-forwarding.png)

The cyan arrow runs from store row 6 (`sd`) at M4 in cycle 80 to load row 7 (`ld`) at its second M4 in cycle 87. It represents the `W 7 6 1` record. Register dependency arrows appear in gold in this theme.

To reproduce this view, generate a patched copy of the standalone Konata 1.2.0 viewer. Open the generated HTML, load `build/trace-forward.kanata`, and select **View → Dependency arrows → Inside-line**.

```sh
python3 sim/patch_konata_issue_ports.py path/to/index.html build/konata-forwarding.html
```

## Worked example of store-address and store-data waits

The [store-wait program](examples/trace-store-wait.S) uses a division to delay a different input to the older store in each loop. In the data loop, the store address is available and the division supplies the data. In the address loop, the store data is available and the division delays the address calculation. Build the example using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-store-wait` for `trace-load` in the source and ELF paths.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --wave build/trace-store-wait.fst --kanata build/trace-store-wait.kanata build/trace-store-wait.elf"
```

Open the FST in Surfer and the matching trace in Konata. Keep **Hide flushed ops** unchecked to preserve the row numbers below. In Surfer, look under `TOP.tb_top.dut.u_lsu`. The low four bits of `lq_wsq[q]` select the store queue entry in the default configuration. The fifth bit is its wrap bit. Bit `q` of `le` marks the load's replay eligibility.

### Store-data wait on row 47

![Surfer showing LQ entry 1 in LS_SQ and SQ entry 1 becoming ready for replay](images/surfer-stdata.png)

![Konata showing the STDATA band on load row 47](images/konata-stdata.png)

1. In Konata Search, enter `j 47` and find `ld a3, 0(s0)` at PC `0x80000048`. In Surfer, zoom to approximately 990–1450 ps. The load's M4 reports a store conflict through `m4_cfl` at cycle 102. At 103, `lq_st[1]` enters `LS_SQ` and `lq_wsq[1]=0x01` identifies SQ entry 1. Its physical address is known (`sq_pok[1]=1`), and its data is still blocking replay.
2. At cycle 139, `sq_soon[1]` and `le[1]` rise. The store can now supply its data in time for the replay. In this run, `sq_dok[1]` is still low at that wakeup.
3. The `STDATA` band spans cycles **103–138**. It ends at replay eligibility in cycle 139. The load enters M1 again at cycle 142.

### Store-address wait on row 615

![Surfer showing LQ entry 18 in LS_STA until SQ entry 3 no longer blocks replay](images/surfer-staddr.png)

![Konata showing the STADDR band on load row 615](images/konata-staddr.png)

1. In Konata Search, enter `j 615` and find `ld a3, 0(s0)` at PC `0x80000070`. In Surfer, zoom to approximately 8190–8650 ps. The load reports the address dependency through `m4_dep` at cycle 822. At 823, `lq_st[18]` enters `LS_STA`, and `lq_wsq[18]=0x13` selects SQ entry 3 with wrap bit 1.
2. At cycle 859, `sq_lkq[3]` and `le[18]` rise. The store address has stopped blocking replay. The store data is already captured (`sq_dok[3]=1`).
3. The `STADDR` band spans cycles **823–858**. It ends at replay eligibility in cycle 859. The load enters M1 again at cycle 862.

In both cases, read the end of the band at the blocker-clear cycle. The later M1 shows when the eligible load actually gets a replay slot.

## Worked example of I-TLB and D-TLB page-table walks

The [`ptebits` directed test](../sw/tests/ptebits.S) exercises Sv39 translation and page faults. Build its ELF and capture a window around cycles 1550–2999 using the default four-wide core.

```sh
make "$PWD/build/tests/ptebits.elf"
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --max 3001 --wave-from 1550 --wave-to 3000 --wave build/ptebits.fst --kanata build/ptebits.kanata build/tests/ptebits.elf"
```

On Windows, run `make sim-image`, then build the ELF from PowerShell with the command below. Use `build/docker-sim/tests/ptebits.elf` as the ELF argument to `make sim-run`.

```powershell
docker run --rm --mount "type=bind,src=$($PWD.Path),dst=/work" tessara-rv64-sim make BUILD=/work/build/docker-sim /work/build/docker-sim/tests/ptebits.elf
```

The short run intentionally stops at the cycle limit after writing both captures. Open `build/ptebits.fst` in Surfer and `build/ptebits.kanata` in Konata. In Konata, leave **Hide flushed ops** unchecked. Use **Search** with `j 2099` for the load or `j 3411` for the fetch.

### D-TLB miss on a load

![Surfer D-TLB walk showing load queue entry 25 in LS_TLB, three page-table reads and mm_done](images/surfer-dtlb.png)

![Konata row 2099 showing DTLBMISS between its first M4 and the replayed M1 through M4](images/konata-dtlb.png)

1. Locate row 2099, `ld t1, 64(a1)` at PC `0x80000240`. At cycle 1623 it is in M4 with a translation miss. At 1624, load queue entry 25 enters `LS_TLB`. The LSU raises `mm_req` at 1625.
2. Under `dut.u_lsu`, follow `pt_req`, `pt_pa`, and `pt_rsp`. This walk reads PTEs at physical addresses `0x80100028`, `0x80101010`, and `0x80102028`. The three responses arrive at cycles 1636, 1645, and 1654.
3. At 1656, `mm_done` pulses. Entry 25 is ready at 1657, so `DTLBMISS` spans cycles 1624–1656 inclusive. The row's next M1 is at 1660. The later replay resolves to a page fault in this test.

### I-TLB miss on a fetch

![Surfer I-TLB walk showing f2_replay, twait, three page-table reads and mmu_done](images/surfer-itlb.png)

![Konata row 3411 showing ITLBMISS and the retried F0 through F2 fetch](images/konata-itlb.png)

1. Locate fetch row 3411 at PC `0x0000000140405000`. Under `dut.u_fe`, `f2_replay` is high at cycle 2134. On the next cycle `twait` and `mmu_req` rise, marking the start of `ITLBMISS`.
2. The same shared `pt_req`, `pt_pa`, and `pt_rsp` signals show the three PTE accesses. Here their responses arrive at cycles 2146, 2155, and 2164. Use the frontend and LSU request signals to identify which side initiated a shared walk.
3. The frontend sees `mmu_done` at 2166. At 2167, `twait` clears and the row restarts at F0. `ITLBMISS` spans cycles 2135–2166 inclusive. The retried fetch produces the `<fetch fault>` label.

For the Surfer views, zoom to approximately 16190–16650 ps and 21310–21740 ps, respectively. The waveform transitions at the rising edge can appear 5 ps before the corresponding Kanata cycle boundary. Both examples distinguish the wait for the MMU from the later retry and its fault.

## Worked example of a branch misprediction

Reuse `build/trace-store-wait.fst` and `build/trace-store-wait.kanata` from the [store-wait walkthrough](#worked-example-of-store-address-and-store-data-waits). The branch is `bnez s4, pc - 20` at PC `0x80000054`. This instance is Konata row 50. It takes the loop back to `0x80000040` after the front end has fetched and dispatched instructions from the fall-through path.

In Surfer, add `dp_go`, `dp_rob`, `br_misp`, `br_tk`, `br_rob`, `kill`, and `be_rd` under `TOP.tb_top.dut`. Under `dut.u_fe`, add `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc`. Zoom to 955–1075 ps. In this capture, inspect cycle `C` at `10*C` ps. In Konata, leave **Hide flushed ops** unchecked and enter `j 50` in **Search**.

| Cycle and time | What to match |
| --- | --- |
| 97–99 (970–990 ps) | Use `dp_go` to qualify each dispatch lane and read its byte of `dp_rob`, with lane 0 in the low byte. At 97, lane 2 gives row 50 ROB tag `0x12` and lane 3 gives the fall-through `fence` (row 51, PC `0x80000058`) tag `0x13`. The next two dispatch groups supply tags `0x14`–`0x1a` for rows 52–58. Match the DS-to-IS transition in Konata at the cycle after dispatch. |
| 103 (1030 ps) | `br_misp[0]=1`, `br_tk[0]=1`, and `br_rob=0x12` identify the taken branch and its ROB tag. In this build, `be_rd[333]` is the redirect valid bit and `be_rd[332:293]` is the corrected PC, `0x80000040`. The packed `kill` bus is `0x4490012`, with `kill.valid=1`, `kill.all=0`, and `kill.rob=0x12`. This squashes the younger ROB entries. In the same cycle, `f0_fire=1` qualifies `f0_pc=0x80000040`. Match that first corrected fetch to `F0` on row 61, `divu t2, s1, s2`. |
| 104–105 (1040–1050 ps) | At 104, `f1_rd=1` and `f1_pc=0x80000040` confirm that the corrected fetch reached F1. Row 61 shows `F1` at 104 and `F2` at 105. The eight younger dispatched rows, 51–58, end at the cycle-104 boundary and appear dimmed. In the raw Kanata file, their `R` records have a final field of `1` for flush, including rows that had already reached `C`. |

![Surfer at 1030 ps showing the branch misprediction, ROB tag 0x12, kill bus, and corrected F0 PC 0x80000040, followed by the same PC in F1](images/surfer-branch.png)

![Konata showing branch row 50, the dimmed fall-through rows 51–58 ending at cycle 104, and F0 on corrected-path row 61 at cycle 103](images/konata-branch.png)

Align the corrected fetch with the **left** edge of the cycle-103 F0 cell and the squash with the **right** edge of cycle 103. Rows 59 and 60 had already ended at cycles 99 and 100. The branch on row 50 survives its own redirect and retires at cycle 155. Row 61 is a new dynamic instance at the loop target, so use its F0 cycle as well as its PC to distinguish it from earlier iterations.

## Worked example of an exception and trap-handler fetch

Reuse the `ptebits` capture from the [page-table walk walkthrough](#worked-example-of-i-tlb-and-d-tlb-page-table-walks). Follow `ld t1, 64(a1)` at PC `0x80000240`, Konata row 2099, past its D-TLB walk and replay. The load raises a synchronous page fault and the processor enters the machine-mode trap handler at `0x80000310`.

In Surfer, add `tr_v`, `tr_int`, `tr_cause`, `tr_epc`, and `mtval` from `TOP.tb_top`. Add `rob_head`, `kill`, and `rob_rd` under `dut`, and `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` under `dut.u_fe`. Zoom to 16610–16725 ps. In this capture, cycle `C` starts at `10*C` ps. In Konata, keep **Hide flushed ops** unchecked.

| Cycle and time | What to match between Surfer and Konata |
| --- | --- |
| 1665 (16650 ps) | At `tr_v=1`, read `tr_int=0`, `tr_cause=0x0d` (load page fault), and `tr_epc=0x80000240`. The ROB head is `0x03` and the packed `kill` bus has `kill.all=1` (bit 27 in this build). In Konata, use **Search** with `j 2099`. Match the faulting load by EPC and by the cycle at which its row ends after the trap edge. |
| 1666 (16660 ps) | The faulting load and younger instructions such as the `jal` on row 2100 and `lui` on row 2101 end at this boundary. Each has a final `R` field of `1` in the raw trace. Use `tr_epc` to identify which of those flushed rows caused the trap. The load reaches the displayed `C` stage before the flush, so check the `R` flag to confirm whether it retired. |
| 1666–1667 (16660–16670 ps) | At 1666, `rob_rd[333]=1` and `rob_rd[332:293]=0x80000310` give the valid redirect and its target in this build. `f0_fire=1` qualifies the matching `f0_pc` in the same cycle. In Konata, jump to row 2161, `csrr s1, mcause` at that PC, and match its F0 at 1666. At 1667, `f1_rd=1` and `f1_pc=0x80000310` match its F1. |

At 1666, `mtval=0x140405040` identifies the faulting data address, while `tr_epc` identifies the instruction that accessed it. To distinguish the first handler fetch from any speculative fetch of the same PC, match both the redirect target and the accepted F0 cycle.

![Surfer at cycle 1665 showing the exception record and full pipeline kill, then the ROB redirect and accepted handler fetch at cycle 1666](images/surfer-exception.png)

![Konata showing the faulting load on row 2099 and younger flushed instructions ending at the cycle-1666 boundary](images/konata-exception-fault.png)

![Konata showing the first handler fetch on row 2161 at PC 0x80000310, followed by F1 and F2](images/konata-exception-handler.png)

## Worked example of mret and the resumed fetch

Continue with the `ptebits` capture from the [exception walkthrough](#worked-example-of-an-exception-and-trap-handler-fetch). Trap entry saved the faulting load's PC, `0x80000240`, in `mepc`. This test's handler executes `csrw mepc, s4` at `0x80000320` to set the return address to `0x80000244`, the instruction after the faulting load. The handler's `mret` is at `0x80000324`.

In Surfer, add `dut.u_csr.mepc` and `ev_v`, `ev_xret`, `ev_xret_m`, and `rob_rd` under `dut`. Add `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` under `dut.u_fe`. Zoom to 16940–17155 ps. In Konata, leave **Hide flushed ops** unchecked and use **Search** with `j 2211` for the CSR write or `j 2257` to see the retiring `mret` and resumed fetch together.

| Cycle and time | What to check |
| --- | --- |
| 1699–1703 (16990–17030 ps) | At the cycle-1699 sample, `mepc` has changed from `0x80000240` to `0x80000244`. In Konata, the CSR write on row 2211 retires at 1702. The earlier `mret` instance on row 2212 is flushed at 1703, and the front end fetches it again as row 2257. |
| 1711 (17110 ps) | Row 2257 ends with a raw `R` record whose final field is `0`, confirming retirement. In Surfer, `ev_v=1` qualifies `ev_xret=1` and `ev_xret_m=1`. Read `mepc=0x80000244` at this machine return event. |
| 1712–1713 (17120–17130 ps) | At 1712, `rob_rd[333]=1` and `rob_rd[332:293]=0x80000244` give the valid redirect and its target in this build. Check `f0_fire=1` with `f0_pc=0x80000244`. Match the first resumed F0 to row 2281, `jal s7, pc + 0x84`. At 1713, `f1_rd=1` and `f1_pc=0x80000244` match F1 on that row. |

![Surfer showing mepc change to 0x80000244, the machine return at cycle 1711, and the matching F0 and F1 PCs](images/surfer-mret.png)

![Konata showing the retiring mret on row 2257 and the resumed F0 on row 2281 at cycle 1712](images/konata-mret.png)

## Worked example of a machine timer interrupt

The [timer example](examples/trace-timer.S) installs a direct-mode machine trap handler, sets `mtimecmp` to `mtime + 32`, enables the machine timer interrupt, and executes `wfi`. The handler reads `mcause` and `mepc`, raises `mtimecmp` and waits for `mip.MTIP` to clear, then executes `mret`. The resumed code checks both saved CSR values before reporting success.

Build the example using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-timer` for `trace-load` in the source and ELF paths. Capture both traces in one run using the default timer settings.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --max 3000 --wave build/trace-timer.fst --kanata build/trace-timer.kanata --log build/trace-timer.commit build/trace-timer.elf"
```

Open the FST in Surfer. Under `TOP.tb_top`, add `mtime`, `irq_mtip`, `tr_v`, `tr_int`, `tr_cause`, and `tr_epc`. Add `mcause` and `mepc` under `dut.u_csr`, `ev_xret` and `rob_rd` under `dut`, and `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` under `dut.u_fe`. Read cycle `C` at `10*C` ps. In Konata, open the matching trace and keep **Hide flushed ops** unchecked.

### Interrupt entry

1. At cycle 192, `mtime` reaches the compare value `0x21` and `irq_mtip` rises. At 206, `tr_v=1`, `tr_int=1`, and `tr_cause=7` identify the accepted machine timer interrupt. `tr_epc=0x80000034` points to `li a0, 3`, the instruction after `wfi`. Use **Search** with `j 229` to find the in-flight instance at that PC. Its raw `R` record has a flush flag of `1` at cycle 207.
2. At cycle 207, `mcause=0x8000000000000007` records the interrupt bit and cause code, and `mepc=0x80000034` saves the resume PC. The ROB redirect points to `0x80000068`. At 208, `f0_fire=1` accepts that PC. Match the fetch to F0 on row 252, `csrr t3, mcause`, followed by `csrr t4, mepc` on row 253. The commit log shows the same CSR values written to `t3` and `t4`.

![Surfer showing timer pending at cycle 192, trap acceptance at 206, the CSR updates at 207, and the handler PC accepted at 208](images/surfer-timer-entry.png)

![Konata showing the interrupted row 229 and the first handler fetch on row 252](images/konata-timer-entry.png)

### Return to the saved PC

1. `irq_mtip` drops at cycle 235 after the handler raises `mtimecmp`. Jump to row 323 for the `mret` at PC `0x80000084`. At 257, the raw `R` record has a flush flag of `0`, confirming retirement. Surfer shows `ev_xret=1` with `mepc` still at `0x80000034`.
2. At cycle 258, `f0_fire=1` qualifies `f0_pc=0x80000034`, and at 259 the same PC reaches F1. Jump to row 384 to match F0 and F1 on the resumed `li a0, 3`. It has the same PC and instruction bits as row 229, but starts at cycle 258 and retires at the cycle-270 boundary.

![Surfer showing timer pending clear, mret, and the accepted resumed PC matching mepc](images/surfer-timer-return.png)

![Konata showing the resumed instruction on row 384 from F0 through C](images/konata-timer-return.png)

## Worked example of a PLIC external interrupt

The [PLIC example](examples/trace-plic.S) uses the simulator's UART transmit-empty interrupt as PLIC source 10. It gives source 10 priority 1, enables it for the machine context with threshold 0, and enables machine external interrupts in `mie` and `mstatus`. The main code loops at `0x80000050` until the handler claims a source.

Build the example using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-plic` for `trace-load` in the source and ELF paths.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --max 3000 --wave build/trace-plic.fst --kanata build/trace-plic.kanata --log build/trace-plic.commit build/trace-plic.elf"
```

In Surfer, add `irq_meip`, `tr_v`, `tr_int`, `tr_cause`, and `tr_epc` from `TOP.tb_top`. Add `mcause` and `mepc` from `dut.u_csr`, `ev_xret` from `dut`, and `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` from `dut.u_fe`. For MMIO, add the top-level AXI address signals `arvalid`, `arready`, `araddr`, `awvalid`, `awready`, and `awaddr`. Read cycle `C` at `10*C` ps. In Konata, open the matching trace and leave **Hide flushed ops** unchecked.

### Interrupt entry

1. `irq_meip` rises at cycle 140 after the UART interrupt is enabled. At 150, `tr_v=1`, `tr_int=1`, and `tr_cause=0x0b` mark acceptance of a machine external interrupt. `tr_epc=0x80000050` points to the loop branch `beqz s3, resumed`. Search for `j 148` in Konata. This instance has a flush flag of `1` in its raw `R` record at cycle 151.
2. At 151, `mcause=0x800000000000000b` records the interrupt bit and cause code, and `mepc=0x80000050` records the resume PC. `f0_fire=1` qualifies `f0_pc=0x80000098`, the handler entry configured in `mtvec`. Match F0 at 151 to row 160, `csrr t3, mcause`, and check F1 at 152. The commit log shows the handler reading the two saved CSR values into `t3` and `t4` on rows 160 and 161.

![Surfer showing machine external interrupt pending at 140, acceptance at 150, and the trap CSRs and handler fetch at 151](images/surfer-plic-entry.png)

![Konata showing the flushed branch on row 148 and the first handler fetch on row 160](images/konata-plic-entry.png)

### Claim, complete, and resume

1. At cycle 180, the bus accepts a read at `0x0c200004`, the machine context's claim/complete register. `irq_meip` drops at 181, and the claim load on row 162 writes source ID 10 to `s3`. This ID identifies the UART source. The cause code 11 identifies the CPU interrupt class.
2. At 201, the bus accepts a read at UART IIR address `0x10000002`. The load on row 163 returns 2 and the read clears the UART transmit-empty interrupt. The completion store on row 165 writes source ID 10 back to `0x0c200004`. Its AXI write address is accepted at 224, after the resumed fetch has started. Follow the bus handshake when timing MMIO side effects.
3. At 220, `ev_xret=1`, `mepc` still holds `0x80000050`, and the `mret` on row 167 ends with a flush flag of `0`. At 221, `f0_fire=1` accepts `f0_pc=0x80000050`, and the same PC reaches F1 at 222. Search for `j 204` to match those stages to the resumed branch. Row 204 retires at the cycle-233 boundary.

![Surfer showing the PLIC claim and IRQ deassertion, the UART clear, the resumed PC, and the PLIC completion write address](images/surfer-plic-return.png)

![Konata showing the resumed branch on row 204 from F0 through C](images/konata-plic-return.png)

## Worked example of a delegated supervisor timer interrupt

The [supervisor timer example](examples/trace-stimer.S) configures Sstc in M-mode, sets `mideleg[5]` to delegate supervisor timer interrupts, and enters S-mode. It sets `stimecmp`, enables `sie.STIE` and `sstatus.SIE`, and executes `wfi`. The supervisor handler reads `scause` and `sepc`, moves `stimecmp` to its maximum value, and executes `sret`. The resumed code checks both saved CSR values.

Build the example using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-stimer` for `trace-load` in the source and ELF paths.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --max 3000 --wave build/trace-stimer.fst --kanata build/trace-stimer.kanata --log build/trace-stimer.commit build/trace-stimer.elf"
```

Open the FST in Surfer. From `TOP.tb_top`, add `mtime`, `prv`, `tr_v`, `tr_int`, `tr_cause`, and `tr_epc`. Under `dut.u_csr`, add `mideleg`, `stimecmp`, `stip_q`, `scause`, and `sepc`. Also add `dut.ev_xret`, `dut.ev_xret_m`, and the `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` signals under `dut.u_fe`. Read cycle `C` at `10*C` ps. In Konata, open the matching trace and keep **Hide flushed ops** unchecked.

### Delegated interrupt entry

1. At cycle 385, the registered timer pending bit `stip_q` rises after the timer reaches `stimecmp=0x22`. At 397, `tr_v=1`, `tr_int=1`, and `tr_cause=5` mark the accepted supervisor timer interrupt. `prv=1` is S-mode, and `mideleg=0x20` shows bit 5 delegated. `tr_epc=0x80000088` identifies `li a0, 3`, immediately after `wfi`. In Konata, **Search** for `j 583`. This in-flight instance ends at the cycle-398 boundary with a flush flag of `1` in its raw `R` record.
2. At 398, `scause=0x8000000000000005` records the interrupt bit and cause code, and `sepc=0x80000088` saves the resume PC. In that same cycle, `f0_fire=1` accepts `f0_pc=0x800000bc`, the handler entry set in `stvec`. Match F0 and F1 at 398 and 399 on row 607, `csrr t3, scause`. Row 608 reads `sepc` into `t4`. The commit log records both CSR values.

![Surfer showing delegation, the supervisor timer pending bit, trap acceptance, scause and sepc, and the first handler fetch](images/surfer-stimer-entry.png)

![Konata showing the flushed instruction on row 583 and the handler starting on row 607](images/konata-stimer-entry.png)

### Return through sret

1. At 423, the handler's write moves `stimecmp` to `0xffffffffffffffff` and `stip_q` clears. The first in-flight `sret` on row 611 is flushed at 427. Search for `j 656` to locate the refetched instance at PC `0x800000cc`. At 435 it retires with a flush flag of `0`, and Surfer shows `ev_xret=1` with `ev_xret_m=0`, identifying a supervisor return.
2. At 436, `f0_fire=1` accepts `f0_pc=0x80000088`, matching `sepc`. At 437, `f1_rd=1` qualifies that same PC in F1. Match both stages to row 668, the resumed instance of `li a0, 3`. It retires at the cycle-448 boundary.

![Surfer showing the timer pending bit clearing, sret, and the resumed fetch matching sepc](images/surfer-stimer-return.png)

![Konata showing the retiring sret on row 656 followed by the resumed instruction on row 668](images/konata-stimer-return.png)

## Worked example of a delegated PLIC supervisor external interrupt

The [supervisor PLIC example](examples/trace-splic.S) routes the simulator's UART transmit-empty interrupt, PLIC source 10, to the supervisor context. M-mode sets source priority 1 and threshold 0, enables source 10 at `0x0c002080`, sets `mideleg[9]`, and installs the direct-mode handler in `stvec`. After entering S-mode, the program enables `sie.SEIE` and `sstatus.SIE` and loops at `0x8000009c`.

Build it using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-splic` for `trace-load` in the source and ELF paths.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --max 3000 --wave build/trace-splic.fst --kanata build/trace-splic.kanata --log build/trace-splic.commit build/trace-splic.elf"
```

In Surfer, add `irq_seip`, `irq_meip`, `prv`, `tr_v`, `tr_int`, `tr_cause`, and `tr_epc` from `TOP.tb_top`. Add `mideleg`, `scause`, and `sepc` under `dut.u_csr`, `ev_xret` and `ev_xret_m` under `dut`, and `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` under `dut.u_fe`. For MMIO, add the top-level AXI read and write address, valid, and ready signals. Read cycle `C` at `10*C` ps. Open the matching trace in Konata and keep **Hide flushed ops** unchecked.

### Delegated interrupt entry

1. `irq_seip` rises at cycle 221 while the core is still in M-mode. At cycle 290, `prv=1`, `mideleg=0x200`, `tr_v=1`, `tr_int=1`, and `tr_cause=9` identify acceptance of the delegated supervisor external interrupt. `tr_epc=0x8000009c` identifies the loop branch. Use **Search** with `j 378` to find its interrupted instance. Its raw `R` record has a flush flag of `1` at cycle 291.
2. At 291, `scause=0x8000000000000009` records the interrupt bit and cause code, and `sepc=0x8000009c` saves the resume PC. `f0_fire=1` accepts `f0_pc=0x800000e4`, the handler entry from `stvec`. Match F0 at 291 and F1 at 292 to row 402, `csrr t3, scause`. Row 403 reads `sepc` into `t4`. Both values appear in the commit log.

![Surfer showing delegated interrupt acceptance, scause and sepc, and the handler fetch at cycle 291](images/surfer-splic-entry.png)

![Konata showing the flushed branch on row 378 and the first handler fetch on row 402](images/konata-splic-entry.png)

### Claim, complete, and return through sret

1. At 314, the bus accepts a claim read at `0x0c201004`, the supervisor context's claim/complete register. `irq_seip` drops at 315. The claim load on row 404 writes source ID 10 to `s3`. Cause code 9 identifies the CPU interrupt class.
2. At 335, the bus accepts the UART IIR read at `0x10000002`. The load on row 405 returns 2, and the read clears the UART transmit-empty interrupt. The completion store on row 407 writes ID 10 to `0x0c201004`. Its AXI write address is accepted at 358, three cycles after the resumed fetch.
3. At 354, `ev_xret=1` and `ev_xret_m=0` identify the supervisor return. Row 409, `sret` at PC `0x80000100`, retires at that boundary. At 355, `f0_fire=1` accepts `f0_pc=0x8000009c`, matching `sepc`. The PC reaches F1 at 356. Use `j 530` to match those stages to the resumed branch, which retires at the cycle-367 boundary.

![Surfer showing the claim and SEIP clearing, sret, and the resumed fetch matching sepc](images/surfer-splic-return.png)

![Konata showing the resumed branch on row 530 from F0 through C](images/konata-splic-return.png)

## Worked example of a delegated supervisor software interrupt

The [supervisor software interrupt example](examples/trace-ssip.S) installs a direct-mode handler in `stvec`, sets `mideleg[1]` in M-mode, and enters S-mode. The S-mode code sets `sie.SSIE`, raises `sip.SSIP`, and then sets `sstatus.SIE`. The handler reads `scause` and `sepc`, clears `sip.SSIP`, and returns with `sret`. The resumed code checks the two saved CSR values and confirms that SSIP is clear.

Build it using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-ssip` for `trace-load` in the source and ELF paths.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --max 3000 --wave build/trace-ssip.fst --kanata build/trace-ssip.kanata --log build/trace-ssip.commit build/trace-ssip.elf"
```

In Surfer, add `prv`, `tr_v`, `tr_int`, `tr_cause`, and `tr_epc` from `TOP.tb_top`. Under `dut.u_csr`, add `mideleg`, `mie`, `s_sie`, `r_ssip`, `scause`, and `sepc`. Add `ev_xret` and `ev_xret_m` under `dut`, and `arr_busy`, `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` under `dut.u_fe`. Read cycle `C` at `10*C` ps. Open the matching trace in Konata and leave **Hide flushed ops** unchecked.

### Pending bit, delegation, and handler fetch

1. At cycle 267, `r_ssip` rises after the write to `sip`. The waveform shows `mie[1]=1` for SSIE, while `s_sie=0` still blocks delivery in S-mode. After SIE is enabled, `tr_v=1`, `tr_int=1`, and `tr_cause=1` at cycle 294 identify the software interrupt. Check `mideleg=0x2` and `prv=1` for delegation and S-mode.
2. `tr_epc=0x80000064` identifies the loop branch `beqz s0, resumed`. Use **Search** with `j 406` for the interrupted instance. Its raw `R` record has a flush flag of `1` at cycle 295. In Surfer, `scause=0x8000000000000001` and `sepc=0x80000064` become visible at that boundary.
3. The redirect puts `0x800000a8` on `f0_pc` at 295. With `arr_busy=1`, `f0_fire` stays low through 296. At 297, `f0_fire=1` accepts the handler PC. Match F0 at 297 and F1 at 298 to row 430, `csrr t3, scause`. Row 431 reads `sepc` into `t4`. Both CSR values appear in the commit log.

![Surfer showing SSIP becoming pending, delegated trap acceptance, scause and sepc, and the two-cycle wait for the handler fetch](images/surfer-ssip-entry.png)

![Konata showing the interrupted branch on row 406 and the first accepted handler fetch on row 430](images/konata-ssip-entry.png)

### Clear SSIP and return through sret

1. `r_ssip` clears at 322 as the handler executes `csrci sip, 2` on row 432. Find the retiring `sret` at PC `0x800000b8` with `j 483`. At 339, its raw `R` record has a flush flag of `0`. The waveform shows `ev_xret=1` and `ev_xret_m=0`, identifying the supervisor return.
2. At 340, `f0_fire=1` accepts `f0_pc=0x80000064`, matching `sepc`. At 341, `f1_rd=1` qualifies that same PC in F1. Match both stages to row 509, the resumed branch, which retires at the cycle-352 boundary.

![Surfer showing SSIP clearing, sret, and the accepted resumed PC matching sepc](images/surfer-ssip-return.png)

![Konata showing the retiring sret on row 483 followed by the resumed branch on row 509](images/konata-ssip-return.png)

## Worked example of a CLINT machine software interrupt

The [CLINT software interrupt example](examples/trace-msip.S) installs a direct-mode handler in `mtvec`, enables `mie.MSIE`, and writes 1 to the hart 0 MSIP register at `0x02000000`. It enables `mstatus.MIE` and loops at `0x80000024`. The handler saves `mcause` and `mepc`, writes 0 to the MSIP register, and polls `mip.MSIP` until it clears before executing `mret`.

Build it using either compiler command in the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement), substituting `trace-msip` for `trace-load` in the source and ELF paths.

```sh
make sim-run WAVE=1 KANATA=1 SIM_ARGS="--cosim --lat 60 --max 3000 --wave build/trace-msip.fst --kanata build/trace-msip.kanata --log build/trace-msip.commit build/trace-msip.elf"
```

In Surfer, add `awvalid`, `awready`, `awaddr`, `wvalid`, `wready`, `wdata`, `irq_msip`, `tr_v`, `tr_int`, `tr_cause`, and `tr_epc` from `TOP.tb_top`. Add `msip_q`, `mcause`, and `mepc` under `dut.u_csr`, `ev_xret` and `ev_xret_m` under `dut`, and `arr_busy`, `f0_fire`, `f0_pc`, `f1_rd`, and `f1_pc` under `dut.u_fe`. Read cycle `C` at `10*C` ps. Open the matching trace in Konata and keep **Hide flushed ops** unchecked.

### MSIP assertion and handler fetch

1. At cycle 128, `awvalid && awready` accepts the write address `0x02000000`. At 129, `wvalid && wready` accepts the data for the store of 1. `irq_msip` rises at 130 and the synchronized CSR input `msip_q` rises at 132.
2. At 140, `tr_v=1`, `tr_int=1`, and `tr_cause=3` identify the accepted machine software interrupt. `tr_epc=0x80000024` points to the loop branch `beqz s1, resumed`. Use **Search** with `j 116` to find the interrupted instance. Its raw `R` record has a flush flag of `1` at 141.
3. At 141, `mcause=0x8000000000000003` records the interrupt bit and cause code, and `mepc=0x80000024` saves the resume PC. With `f0_fire=1`, `f0_pc=0x8000005c` is the first accepted fetch at the handler entry. Match F0 at 141 and F1 at 142 to row 140, `csrr t3, mcause`. Row 141 reads `mepc` into `t4`. The commit log shows both values.

![Surfer showing the CLINT write, MSIP assertion, machine trap CSRs, and handler fetch](images/surfer-msip-entry.png)

![Konata showing the interrupted branch on row 116 and the first handler fetch on row 140](images/konata-msip-entry.png)

### Clear MSIP and return through mret

1. The handler's store of zero on row 142 retires at 162. The bus accepts the CLINT write address at 166 and zero data at 167. `irq_msip` drops at 168 and `msip_q` drops at 170. The commit log shows the handler's first `mip` read returning `0x8` and the next returning `0x0`.
2. At 190, `ev_xret=1` and `ev_xret_m=1` identify the machine return. Use `j 154` to find the retiring `mret` at PC `0x80000078`. At 191, `f0_pc` already matches `mepc`, but `arr_busy=1` keeps `f0_fire=0`. At 192, `f0_fire=1` accepts `0x80000024`. Match F0 at 192 and F1 at 193 to row 181, the resumed branch, which retires at the cycle-204 boundary.

![Surfer showing the MSIP clear write, the machine return, and the first accepted resumed fetch](images/surfer-msip-return.png)

![Konata showing the retiring mret on row 154 and the resumed branch on row 181](images/konata-msip-return.png)

## PC, retirement, and architectural registers

| Scope | Signals | What to check |
| --- | --- | --- |
| `TOP.tb_top` | `clk`, `rst_n`, `boot_pc` | Use rising clock edges after reset deasserts. |
| `TOP.tb_top` | `c_v[i]`, `c_pc[i]`, `c_inst[i]`, `c_rvc[i]` | `c_v[i]` qualifies the retired PC and instruction in slot `i`. Use this PC to compare executed instructions with the ELF disassembly or Spike. `c_rvc[i]` marks a compressed instruction. |
| `TOP.tb_top` | `c_rdv[i]`, `c_fp[i]`, `c_rd[i]`, `c_wd[i]` | When `c_v[i]` and `c_rdv[i]` are both high, `c_rd[i]` is the architectural register number and `c_wd[i]` is the value. `c_fp[i]` selects the FP bank. Apply writes in increasing slot order; integer `x0` stays zero. |
| `TOP.tb_top` | `tr_v`, `tr_int`, `tr_cause`, `tr_epc`, `prv`, `xtval_v`, `mtval`, `stval` | `tr_v` qualifies the trap record. `tr_int` identifies an interrupt. Use the trap EPC and cause to explain redirects and inspect the trap-value CSRs when `xtval_v` is high. |
| `dut.u_csr` | `mstatus`, `satp`, `mepc`, `sepc`, `mcause`, `scause` | Inspect privilege and translation settings, or the trap state retained after the trace pulse. |
| `TOP.tb_top` | `st_v`, `st_pa`, `st_mask`, `st_data` | Memory-write trace. Read the byte mask with the physical address and data. This event is produced by the LSU and can occur after the store retires. |

An architectural register history comes from the valid retirement writes, starting at reset or a known register state. The physical register file can contain speculative values. Use the following groups to track an operand before retirement.

Open `build/trace-load.fst` in [Surfer](https://app.surfer-project.org/) and `build/trace-load.kanata` in Konata. Both files come from the [load walkthrough](#worked-example-of-a-load-from-fetch-to-retirement). Zoom the waveform to approximately 1490–1600 ps and place the cursor at 1510 ps. In Konata, leave **Hide flushed ops** unchecked, enter `j 2` in **Search**, and pan until the cycle ruler shows 150–159.

![Surfer at 1510 ps showing the load retirement write of a1=7, the following add write of a0=1, and the later store write to 0x80001000](images/surfer-retire.png)

At 1510 ps, `c_v[0]=1`, `c_rdv[0]=1`, and `c_fp[0]=0`. Slot 0 has `c_pc[0]=0x80000008`, `c_inst[0]=0x00043583`, `c_rd[0]=11`, and `c_wd[0]=7`, which is the load's write to `a1`. The next retirement group writes `a0=1`. Later, `st_v` pulses with `st_pa=0x80001000`, `st_mask=0xff`, and `st_data=1` for the store of that result.

![Konata cycle ruler from 150 to 159, with the load on row 2 in C at 151, the add on row 3 in C at 152, and the store on row 6 in C at 156](images/konata-retire.png)

In Konata, read the `C` stages on the cycle ruler. Row 2 is in `C` at cycle 151 and retires at 152. Row 3, `addi a0, a1, -6`, is in `C` at 152. Row 6, `sd a0, 0(t0)`, reaches `C` at 156. The numbers on rows 4, 5, and 7 count how long those rows have waited in `C`. Match the `C` stages to the retirement writes above. The memory-write pulse can appear after the store's `C` stage.

The trap fields in the table come from the trap record. The [exception walkthrough](#worked-example-of-an-exception-and-trap-handler-fetch) shows `tr_v`, `tr_cause`, and `tr_epc` with the faulting Konata row.

![Surfer at cycle 1665 showing the exception record and full pipeline kill, then the ROB redirect and accepted handler fetch at cycle 1666](images/surfer-exception.png)

![Konata showing the faulting load on row 2099 and younger flushed instructions ending at the cycle-1666 boundary](images/konata-exception-fault.png)

## Fetch, dispatch, and execution

| Scope | Signals | What to check |
| --- | --- | --- |
| `dut.u_fe` | `f0_fire`, `f0_pc` | Sample the F0 fetch PC when the request starts. |
| `dut.u_fe` | `f1_rd`, `f1_pc`, `f1_adv` | `f1_rd` marks the registered F0 request. `f1_adv` is the transfer into F2. |
| `dut.u_fe` | `f2_v`, `f2_pc`, `f2_pa`, `f2_done`, `push_v`, `push_rdy` | `f2_v` qualifies the current F2 fetch. Use `push_v` to identify delivery to the instruction buffer. |
| `dut.u_fe` | `rd`, `x_push`, `x_pop`, `b_v`, `b_pc`, `b_raw` | The redirect structure contains `valid` and `pc`. Decode FIFO traffic is visible on `x_push` and `x_pop`. `b_v[i]` qualifies the PC and raw instruction in decode slot `i`. |
| `dut` | `d_take`, `rn_take`, `dp_go`, `dp_rob`, `dp_lq`, `dp_sq` | Follow decode, rename, and dispatch. At `dp_go[i]`, record the ROB tag and applicable load or store queue tag. Use the full tags, including the wrap bits, to identify instructions across cycles. |
| `dut` | `t1`, `t2`, `t3`, `lrdv`, `lrdfp`, `lpd` | Physical source tags and destination information at dispatch. Match each source to the last live writer of the same physical tag and register bank. Read sources before recording that slot's destination, and process simultaneous dispatch slots in increasing order. |
| `dut` | `s_v`, `s_r`, `sm_v`, `sm_r`, `sf_v`, `sf_r` | Integer, memory, and FP issue grants and their ROB tags. These are the operations entering register read. |
| `dut` | `r_v`, `rm_v`, `rf_v`, `e_v`, `fx_v`, `wbi`, `wbf` | Register-read and execution occupancy, then integer and FP physical writeback. |
| `dut.u_irf`, `dut.u_frf` | `ra`, `rd`, `w` | Packed read addresses, read data, and write ports of the physical register files. |
| `dut`, `dut.u_rob` | `dut.kill`, `dut.rob_head`, `dut.u_rob.tl`, `dut.u_rob.cp_v` | Follow redirects, ROB head and tail, and completion. A speculative PC can disappear when its instruction is squashed. |

Reuse `build/trace-load.fst` and `build/trace-load.kanata`. The first fetch block starts at `0x80000000` and contains the load on row 2. Cycle `C` starts at `10*C` ps.

In Surfer, add `f0_fire`, `f0_pc`, `f1_rd`, `f1_pc`, `f2_v`, `f2_pc`, `ic_wait`, and `ic_hit` under `dut.u_fe`. Zoom to 0–120 ps and place the cursor at 15 ps. In Konata, enter `j 0` in **Search**.

![Surfer at 15 ps showing the first fetch request for 0x80000000, then F1, F2, and the instruction-cache wait](images/surfer-fetch.png)

At 15 ps, `f0_fire=1` and `f0_pc=0x80000000`. The same PC reaches F1 and then F2. `ic_wait` rises while F2 waits for the cold instruction-cache fill, and `ic_hit` stays low.

![Konata showing rows 0 through 2 in F0, F1, and F2, then the F2:ICMISS wait](images/konata-fetch.png)

Rows 0, 1, and 2 share that fetch block. Each row shows `F0` at cycle 1, `F1` at 2, and `F2` at 3. `F2:ICMISS` starts at cycle 4. The stall counters are wait counts, not absolute cycles.

After the fill, zoom Surfer to approximately 660–830 ps and add `push_v` and `b_v` from `dut.u_fe`, plus `dp_go`, `dp_rob`, and `sm_v` from `dut`. Place the cursor at 720 ps. In Konata, enter `j 0` again and move the view to cycle 68.

![Surfer at 720 ps showing the returned fetch block, decode valids, dispatch grants, memory issue, and the load M4 miss](images/surfer-pipe.png)

At 680 ps the first block returns and `push_v` rises. Decode then presents the block on `b_v`. At 720 ps, `dp_go` qualifies dispatch and `dp_rob` carries the ROB tags. The load issues on `sm_v`, and `m4_miss[0]` pulses when that first data lookup misses.

![Konata showing row 2 leaving F2:ICMISS, then dispatch, issue, M1 through M4, and the start of DCMISS](images/konata-pipe.png)

On row 2, `F2` returns at cycle 68, followed by `IB`, `D`, `RN`, and `DS`. The load enters `IS`, then `RR:L0`, and occupies M1 through M4 at cycles 77–80. `DCMISS` starts at 81. Row 0, the `auipc` from the same block, reaches `C` at 77.

## Cache, TLB, and store forwarding

| Scope | Signals | What to check |
| --- | --- | --- |
| `dut.u_fe`, `dut.u_fe.u_ic` | `f2_look`, `ic_hit`, `ic_wait`, `ic_nobuf`, `u_ic.miss` | `ic_hit` is the cache result for an active lookup. `ic_wait` qualifies the F2 wait and `u_ic.miss` indicates the cache's new miss request condition. A miss already outstanding can keep `ic_wait` high. |
| `dut.u_lsu`, `dut.u_lsu.u_dc` | `m1`–`m4`, `m3_pa`, `u_dc.m3_hit`, `m4_miss`, `m4_ok`, `cp_ld_v` | Follow a memory operation by the valid bit, operation kind, and ROB tag in its M-stage record. Check the D-cache hit in M3 and the miss or completion status in M4. |
| `dut.u_lsu` | `lq_v[q]`, `lq_st[q]`, `lq_rob[q]`, `lq_id[q]`, `lq_pa[q]`, `le[q]`, `ms_v[e]`, `ms_beat[e]` | Identify the valid load queue row. When it is in `LS_MSHR`, `lq_id` selects the miss entry and `lq_pa[q][5:4]` selects the required 16-byte fill beat. `le[q]` marks replay eligibility. |
| `dut.u_fe` | `itlb_hit`, `f2_replay`, `twait`, `mmu_req`, `mmu_ack`, `mmu_done` | Read the ITLB result for the F1 lookup. An F2 translation miss triggers replay and holds `twait` until translation finishes or the fetch is redirected. |
| `dut.u_lsu` | `m2_xl`, `dt_hit`, `m3_tm`, `m4_tm`, `mm_req`, `mm_ack`, `mm_done`, `lq_st[q]`, `sq_tw[q]` | Qualify the DTLB result with the active translated M2 access. Loads wait in `LS_TLB`. Store addresses set `sq_tw`. |
| `dut.u_mmu`, `dut.u_lsu` | `u_mmu.i_req`, `u_mmu.d_req`, `u_mmu.flt`, `u_lsu.pt_req`, `u_lsu.pt_pa`, `u_lsu.pt_rsp`, `u_lsu.pt_data`, `u_lsu.pt_err` | Inspect page-table reads when diagnosing a long translation wait or fault. |
| `dut.u_lsu` | `lq_wsq[q]`, `sq_v[q]`, `sq_rob[q]`, `sq_lkq[q]`, `sq_pok[q]`, `sq_soon[q]`, `sq_dok[q]` | Identify the blocking store. `sq_lkq` indicates address readiness for replay, `sq_pok` marks a resolved physical address, and `sq_soon` indicates data can meet a replay. `sq_dok` marks data already captured in the store queue. |
| `dut.u_lsu` | `sf_v`, `sf_ix`, `m3_sfo`, `m3_fwd`, `m3_dw`, `cp_ld_v` | Read the candidate store in M2, the registered selection and actual forward in M3, then load completion in M4. Use the selected SQ entry's ROB tag to find the producer instruction. |
| `dut.u_lsu`, `dut.u_lsu.u_dc` | `enq_v`, `enq_rdy`, `enq_pa`, `enq_mask`, `enq_data`, `u_dc.eix`, `u_dc.wmh`, `u_dc.wmsk[e]`, `u_dc.wdat[e]` | For write-buffer forwarding, follow accepted enqueues and track the last writer of each byte. On M3, `wmh` selects the matching entry and half and `wmsk` selects its valid bytes. A load can take bytes from several stores. |

When `lq_st[q]` is displayed numerically, the main wait states are `3` (`LS_TLB`), `4` (`LS_MSHR`), `5` (`LS_SQ`), and `6` (`LS_STA`). `8` is `LS_RDY`. The write-buffer enqueue address `enq_pa[39:3]` is an 8-byte-aligned address without its three low zero bits.

The load capture shows the cache rows of this table. Open `build/trace-load.fst` in Surfer and `build/trace-load.kanata` in Konata. Add `u_dc.m3_hit`, `m4_miss`, `m4_ok`, `lq_st[0]`, `le`, and `cp_ld_v` under `dut.u_lsu`, and `ic_hit` and `ic_wait` under `dut.u_fe`. Zoom to approximately 780–1540 ps and place the cursor at 1490 ps. In Konata, enter `j 2` in **Search**.

![Surfer showing the load M4 miss, LS_MSHR wait, replay hit and completion, with the instruction-cache wait cycling during later fetches](images/surfer-cache.png)

`m4_miss[0]` pulses near 800 ps. Load-queue entry 0 then stays in `LS_MSHR` until the required fill beat makes `le[0]` high. The replay reports `m3_hit[0]=1`, and `cp_ld_v[0]` marks completion. The cursor at 1490 ps sits on that replay hit. `ic_wait` can rise again on later fetches after this load has already missed.

![Konata showing row 2 with DCMISS between its first M4 and the replayed M1 through M4 sequence](images/konata-cache.png)

On row 2, the first M4 is at cycle 80 and `DCMISS` covers the fill wait. The replayed M1 through M4 follow, and `C` is at 151. The earlier [I-cache and D-cache walkthrough](#worked-example-of-i-cache-and-d-cache-refills) follows the same miss through the AXI beats.

The translation rows use the `ptebits` capture. Zoom Surfer to approximately 16190–16650 ps for the D-TLB walk, and use Konata **Search** with `j 2099`.

![Surfer D-TLB walk showing load queue entry 25 in LS_TLB, three page-table reads and mm_done](images/surfer-dtlb.png)

![Konata row 2099 showing DTLBMISS between its first M4 and the replayed M1 through M4](images/konata-dtlb.png)

Store-to-load forwarding uses `build/trace-forward.fst` and `build/trace-forward.kanata`. Zoom Surfer to approximately 740–900 ps and place the cursor at 860 ps. In Konata, enter `j 6` in **Search**.

![Surfer waveform at 860 ps showing the store-queue selection in M3 and the following M4 forwarding and completion pulses](images/surfer-forwarding.png)

![Konata 1.2.0 with a cyan arrow from store row 6 to load row 7 at the load's second M4](images/konata-forwarding.png)

## Match a Kanata stall to the waveform

The simulator dumps time `10*C` before the rising edge of cycle `C` and `10*C+5` after it, in FST time units. A registered stage entered on that edge is shown in Kanata at cycle `C+1`. For a commit, compare the value of `c_v` before the edge with the commit log for cycle `C` and Kanata retirement at `C+1`.

| Kanata label | First labeled cycle | First cycle after the label |
| --- | --- | --- |
| `F2:ICMISS` | F2 is still waiting for instruction data after its initial lookup. | The fetch can obtain its data or its wait is cleared. The initial cold fetch with the default memory latency shows normal F2 at cycle 3, the wait at cycles 4–67, and normal F2 again at 68. |
| `DCMISS` | The load has left M4 and is waiting for its required fill beat. The atomic slow path can also enter a fill wait. | The required beat is available, the miss entry clears, or the operation is squashed. M1 can occur later if replay is waiting for a port. |
| `ITLBMISS` | The first cycle with `twait` high, after F2 detects the translation miss. | The frontend wait clears before the fetch retries. A fetch discarded before creating a row is visible in the FST only. |
| `DTLBMISS` | After M4 when the load is in `LS_TLB` or the store address is waiting in the SQ. | The entry leaves its translation wait after MMU completion or a squash. |
| `STADDR` | A load is blocked by an older store's unresolved address. Check `LS_STA` or an unresolved matching store in `LS_SQ`. | The address stops blocking replay, the wait changes cause, or the load is squashed. |
| `STDATA` | A matching store covers the load's bytes and has a resolved address, but its data is still blocking replay. | The store can supply the data in time for replay (`sq_soon` can precede `sq_dok`), or the load is no longer blocked by that store. |

Match each label to the waveform wait and to the Konata band. The captures below are the same files used in the worked examples. In Konata, leave **Hide flushed ops** unchecked. Stall cells after a named wait are counters, so read the cycle ruler and the named stages rather than those counter values.

`F2:ICMISS` uses `build/trace-load.fst` and `build/trace-load.kanata`. In Surfer, follow `ic_wait` and the AXI ID 5 return. In Konata, enter `j 2` in **Search**.

![Surfer showing the initial fetch request, return beats for AXI ID 5, and the instruction cache wait clearing](images/surfer-icache.png)

![Konata showing row 2 across F2:ICMISS and the transition back to F2 and into IB](images/konata-icache.png)

`DCMISS` uses the same load capture. In Surfer, follow `lq_st[0]` in `LS_MSHR`, `le[0]`, and `cp_ld_v[0]`. In Konata, keep row 2 in view.

![Surfer showing the M4 miss pulse, the LS_MSHR wait, fill beats, replay completion, and the retirement-valid pulse at 1510 ps](images/surfer-load.png)

![Konata showing row 2 with its first M4, DCMISS interval, replayed M1 through M4, and final C stage](images/konata-load.png)

`DTLBMISS` and `ITLBMISS` use `build/ptebits.fst` and `build/ptebits.kanata`. Enter `j 2099` for the load or `j 3411` for the fetch.

![Surfer D-TLB walk showing load queue entry 25 in LS_TLB, three page-table reads and mm_done](images/surfer-dtlb.png)

![Konata row 2099 showing DTLBMISS between its first M4 and the replayed M1 through M4](images/konata-dtlb.png)

![Surfer I-TLB walk showing f2_replay, twait, three page-table reads and mmu_done](images/surfer-itlb.png)

![Konata row 3411 showing ITLBMISS and the retried F0 through F2 fetch](images/konata-itlb.png)

`STDATA` and `STADDR` use `build/trace-store-wait.fst` and `build/trace-store-wait.kanata`. Enter `j 47` for the data wait or `j 615` for the address wait.

![Surfer showing LQ entry 1 in LS_SQ and SQ entry 1 becoming ready for replay](images/surfer-stdata.png)

![Konata showing the STDATA band on load row 47](images/konata-stdata.png)

![Surfer showing LQ entry 18 in LS_STA until SQ entry 3 no longer blocks replay](images/surfer-staddr.png)

![Konata showing the STADDR band on load row 615](images/konata-staddr.png)

If a cache fill appears late, follow the AXI read address with `arvalid`, `arready`, `araddr`, and `arid` at `TOP.tb_top`. Match the response by `rid` and count beats on `rvalid && rready`; `rlast` marks the final beat. For writes use `awvalid`, `awready`, `awaddr`, `awid`, then `wvalid`, `wready`, `wdata`, `wstrb`, `wlast`, and finally `bvalid`, `bready`, `bid`, `bresp`.

For stage definitions and widths, see the [pipeline description](architecture.md#pipeline). For AXI IDs and interfaces, see the [interface reference](interfaces.md).
