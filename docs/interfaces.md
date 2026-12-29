# Interfaces of the core

Top level: `rtl/lv_core.sv`. Types and sizes: `rtl/lv_pkg.sv`. `rtl/lv_top.sv` is the core together with its
memories, made with OpenRAM; it has the same ports without the SRAM and trace ports.

## Use in a system on a chip

1. Compile the files of `rtl/files.f` in this order, then `rtl/lv_top.sv`. The path of the list is `rtl/`.
2. Provide the memories: `lv_top` uses modules with the names and pins of the OpenRAM macros, `lvram_ic_tag`, `lvram_dc_tag`,
   `lvram_dc_dat`, `lvram_stlb`, `lvram_btb`, `lvram_bht` and `lvram_tage`. For an FPGA they can be made of block RAM. The rules
   for them are below. Or connect other memories to the SRAM ports of `lv_core`.
3. Set the options as macros of the whole compilation, for example `+define+LV_ISSUE=2 +define+LV_ROB_N=32`. No file has to be
   changed. An option that is not set has its default, and illegal values of most options stop the build with a message.
4. Define `SYNTHESIS` for synthesis.

## Options

| Macro | Default with 1, 2, 4 issues | Meaning |
|---|---|---|
| `LV_ISSUE` | 4 without the macro | instructions per cycle: 1, 2, 4. All other defaults follow from it |
| `LV_OOO` | 1 | 1: out of order, 0: issue in program order |
| `LV_ROB_N` | 32, 64, 128 | reorder buffer: a power of two from 4 to 256, at least twice `LV_ISSUE` |
| `LV_NPI` | 64, 96, 128 | integer physical registers: a multiple of 16 from 48 to 128 |
| `LV_NPF` | 64 | floating-point physical registers: the same |
| `LV_NSNAP` | 8, 16, 32 | rename checkpoints, one for each branch under way: a power of two, at least 4 |
| `LV_IQ_INT`, `LV_IQ_MEM`, `LV_IQ_FP` | 12; 8, 12, 24; 8, 12, 12 | entries of each integer issue queue, of the memory and the floating-point queue |
| `LV_IQ_INT_E`, `LV_IQ_MEM_E`, `LV_IQ_FP_E` | 1, 2, 1; 1, 2, 2; 1, 2, 2 | instructions per cycle that a queue can take |
| `LV_NLP` | 1, 2, 2 | loads per cycle: 1 or 2 |
| `LV_NSP` | 0, 0, 1 | 1: store addresses have a port of their own and start beside the loads, and a store can join an entry of the store buffer that is just being written. 0: they use port 0 of the loads. Always 0 with `LV_OOO` = 0 |
| `LV_LQ_N` | 16, 32, 32 | load queue: a power of two, at least 8 and twice `LV_ISSUE` |
| `LV_SQ_N` | 16 | store queue: a power of two, at least 4 and twice `LV_ISSUE` |
| `LV_SB_N` | 8 | store buffer: 0 (none) or a power of two from 2 to 64 |
| `LV_BTB_N` | 1024, 1024, 2048 | branch targets: 0 (none) or a power of two from 64 to 16384. Changes the shape of the memory `btb` |
| `LV_NB_N` | 64 | next-block table: a power of two |
| `LV_TG_N` | 4, 4, 6 | tagged tables of the direction predictor: 4 to 6. Changes the number of the memories `tage` |
| `LV_GHR_W` | 64, 64, 128 | bits of the global history: 32 to 256; from 97 on the tables use longer parts of it, and below 37, 39 or 43 (with 4, 5 or 6 tables) the last two tables use the same |
| `LV_TG_AGE` | 4 | 1 to 8: useful entries of these tables are given free after a time, and a wrong prediction gets up to two entries. The number is the weight of a wrong prediction that finds no room: the higher, the sooner. 0: they stay |
| `LV_BR_LATE` | 1 | 1: a branch that the BTB does not have and the direction tables call taken is followed from the decode stage on |
| `LV_TRN_ORD` | 1 | 1: branches train the direction tables in program order, after all older ones are resolved. 0: when they are resolved, also behind a mispredicted branch |
| `LV_TRN_LAST` | 2 | last writes of the direction tables that the training remembers, 0 to 4: a branch goes on from there if its counter has changed since its prediction. 0: from the counter that it read then |
| `LV_RAS_COPY` | 1 | 1: a second stack holds the return addresses of the calls that have retired, and a trap, a CSR write and everything else that empties the pipeline takes the return stack from it. 0: only its position |
| `LV_IC_WAYS` | 8 | ways of the I-cache, 4 KiB each: a power of two. Changes the shape of the memory `ic_tag` |
| `LV_DC_WAYS` | 4, 4, 8 | ways of the D-cache, 4 KiB each: 4, 8 or 16. `lv_top` follows it |
| `LV_MSHR_N` | 8 | miss registers of the D-cache: lines on their way from the memory. 4, 8 or 16; with 16 the bus has 5 bits for the ID |
| `LV_EV_N` | 4 | evict buffers of the D-cache: lines on their way to the memory, until it answers. 2 or 4 |
| `LV_PS_N`, `LV_PS_DEG` | 4, 6 | prefetcher of the D-cache: streams, a power of two from 2 on, and lines that a stream runs ahead, 1 to 15 |
| `LV_PS_FREE` | 2 | miss registers that have to be free before the prefetcher takes one |
| `LV_IC_FB_N`, `LV_IC_PF_N` | 2, 1 | fill buffers of the I-cache, 2 or 4, and lines that it fetches ahead after a miss, at most one fewer |
| `LV_PMP_N` | 16 | entries of the physical memory protection that can be written: 1 to 64 |
| `LV_HPM_N` | 8 | [event counters](performance-counters.md): 1 to 29 |
| `LV_FP_LAT_FMA_S`, `_FMA_D`, `_CONV_S`, `_CONV_D`, `_MISC_S`, `_MISC_D` | 4, 5, 3, 3, 2, 2 | cycles of the floating-point units, see below |
| `LV_RF_LUTRAM` | 0 | 1, for an FPGA: physical registers in LUT RAM instead of flip-flops |
| `LV_MUL_DSP` | 0 | 1, for an FPGA: multipliers in DSP slices instead of adder trees |

The last two change neither the results nor the number of cycles; [fpga.md](fpga.md) uses them. What the sizes are worth: [benchmarks.md](benchmarks.md). The widths
in `lv_top` fit the default shapes of the memories; with other values of `LV_BTB_N` or `LV_IC_WAYS` they have to be changed there.

## SRAM ports

The core holds no large memory. Every array is a pair of ports on `lv_core`:
`sram_<name>_req` (driven by the core) and `sram_<name>_rd` (read data).

| Port     | Macros | Words x bits | Type | Write mask        | Holds |
|----------|--------|--------------|------|-------------------|-------|
| `ic_tag` | 1      | 64 x 224     | 1RW  | per way (28 bits) | I-cache tags, 8 ways side by side |
| `ic_dat` | 2 x 8  | 128 x 128    | 1RW  | none              | I-cache data, `[bank][way]`, address = {set, 32-byte beat} |
| `dc_tag` | 2 x 2  | 64 x 80      | 1RW  | per way (20 bits) | D-cache tags without their lowest 8 bits, `[copy]`, one copy for each load port; a macro has 4 ways |
| `dc_dat` | 2 x 8  | 256 x 128    | 1RW  | per byte          | D-cache data, `[copy][way]`, address = {set, 16-byte beat} |
| `stlb`   | 1      | 128 x 280    | 1RW  | per way (70 bits) | second-level TLB, 4 ways |
| `btb`    | 2 x 2  | 512 x 59     | 1R1W | none              | branch targets, `[bank][way]` |
| `bht`    | 2      | 2048 x 8     | 1R1W | per 2-bit counter | branch direction counters, `[bank]` |
| `tage`   | 2 x 6  | 512 x 16     | 1R1W | none              | tagged branch direction tables, `[bank][table]` |

The table is for 4 issues: a fetch reads two banks, and the D-cache has 8 ways. With 1 and 2 issues there is one bank: 8 `ic_dat` of 256 x 128, 2 `btb`, one `bht` and
4 `tage`. The D-cache then has 4 ways: one `dc_tag` and 4 `dc_dat` in each copy (with 16 ways 4 and 16). A core with one load port (`LV_NLP` = 1) has only one copy.

Rules a macro (or its wrapper) has to follow:

* All inputs are sampled at the rising clock edge.
* Read data has to be valid at the end of the next cycle, and only then. The core takes it
  straight into a register: no gate and no other load is on the read data ports. An address
  given in cycle n therefore has its data in a register of the core in cycle n+2, and the macro
  has the whole cycle n+1 for its access. The macro need not hold its output any longer. Where
  a stage cannot take the data, the core gives the address again.
* 1RW: `en & ~we` reads; `en & we` writes the groups selected by the mask. Read
  data after a write is never used.
* The two copies of the D-cache arrays are always written together, with the same address, mask
  and data, and never while one of them is read. A macro with two read/write ports can
  therefore replace both copies; connect the write to only one of its ports.
* 1R1W: the core never reads and writes the same word in one cycle.
* No reset or initialisation is needed. Valid bits are flip-flops in the core; the BTB keeps
  them in the macro, and the core clears it in the first ~1000 cycles after reset.

`sim/sram_model.sv` has behavioural models that offer nothing beyond these rules:
contents start random, a write destroys the read data, read data changes to its inverse after
one cycle, and a read/write collision is reported as an error. `sim/tb_top.sv` shows how to connect them; replace the
`sram_1rw` / `sram_1r1w` instances with the macros of your process. Wide words can be
split across several narrow macros that share address and enable.

`rtl/lv_top.sv` does this for OpenRAM. Its macros start an access with the falling clock edge and drop the
read data after the next rising edge, which is exactly what the rules allow. They need no logic around them.

To change the size of a cache, TLB or predictor table, edit the parameters in
`lv_pkg`; the port widths follow. `make` has options for the issue width, the BTB, the store queue and the store
buffer (`ISSUE=4 BTB=4096 SQ=32 SB=16`; `BTB=0` and `SB=0` leave them out, `ROB=` sets the size of the reorder buffer, `DC=` that of the D-cache in KiB and `OOO=0` makes the core issue in order, see [benchmarks.md](benchmarks.md)). Others can be
set on the command line, such as the number of I-cache ways (`+define+LV_IC_WAYS=4`),
rename checkpoints, issue queue entries and load queue entries (`LV_NSNAP`, `LV_IQ_INT`, `LV_IQ_MEM`,
`LV_LQ_N`). Checkpoints and load queue entries must be powers of two. The cache ways must stay at 4 KiB or below
(64 sets x 64 bytes), because the caches are indexed with untranslated address bits.

## Floating-point unit

`rtl/lv_fpu_if.sv` connects the core to a floating-point unit. The latency of every
operation class is a separate number for single and double precision:

| Macro (default)                              | Operations |
|----------------------------------------------|------------|
| `LV_FP_LAT_FMA_S` (4), `LV_FP_LAT_FMA_D` (5)   | add, subtract, multiply, fused multiply-add |
| `LV_FP_LAT_CONV_S` (3), `LV_FP_LAT_CONV_D` (3) | conversions; those from and to half precision count for the other format |
| `LV_FP_LAT_MISC_S` (2), `LV_FP_LAT_MISC_D` (2) | sign injection, min/max, compare, classify, moves; those of half precision count as single |
| no parameter                                 | divide and square root: done/take handshake, any latency |

Each latency can be 2 to 8 cycles. Set one on the command line, for example
`+define+LV_FP_LAT_FMA_D=6`, or edit `lv_pkg`.

How the core uses the numbers: when it issues an operation it reserves the result
bus for the cycle in which the result will appear. An operation that would collide
with an earlier one waits, so units of different latency can share one result port
without arbitration. Dependent instructions are woken early, so the latency is also
the distance between dependent operations.

To attach your own unit, replace `rtl/lv_fpu.sv` (or one of its sub-units) with a
module that has an `lv_fpu_if.unit` port and meets the contract at the top of
`lv_fpu_if.sv`:

* A fixed-latency request seen in cycle t drives `rsp_data`/`rsp_flags` in cycle
  t + L - 1. The unit is fully pipelined and has no stall input.
* Divide and square root: one at a time; `div_done` and the result stay until `div_take`.
* Values in single and half precision are NaN-boxed in 64 bits.
* Flushes are handled by the core; `div_kill` aborts a running divide.

## Memory bus

One AXI4 master, 128-bit data, 40-bit address, 4-bit ID (`AXI_IDW` in `lv_pkg`: 5 bits with 16 miss registers).

| ID | Traffic | Bursts |
|----|---------|--------|
| 0 to 3, 12 to 15 | D-cache: reads with the number of the miss register, writes 0 to 3 with the one of the evict buffer | 4 beats of 16 bytes; reads are WRAP (critical beat first) |
| 4 to 7 | I-cache: reads with the number of the fill buffer | 4 beats of 16 bytes, WRAP |
| 8 | uncached accesses | 1 beat, naturally aligned |

The miss registers 4 to 7 have the IDs 12 to 15; bit 4, if there is one, adds 8 to the number of the register.

* At most one read and one write with the same ID are open. The core does not need more from the system than the order that AXI gives to one ID: reads and writes with
  different IDs may complete in any order, and a write may overtake a read. The D-cache never opens a read of a line whose write has not been answered, nor a second write of it.
* Open at the same time: 8 reads of the D-cache (`LV_MSHR_N`), 2 of the I-cache (`LV_IC_FB_N`) and one access that is not cached; 4 writes of lines
  (`LV_EV_N`) and the one of a store that is not cached. An interconnect or memory controller that takes fewer makes the core slower, but nothing else.

Memory below `0x8000_0000` is
uncached and strongly ordered I/O; `0x8000_0000` up to the `dram_end` input is
cacheable; anything else raises an access fault. Software can mark pages of the cacheable part as not cached (Svpbmt). Single accesses
with ID 8 then go there as well, so the memory controller has to take transfers of 1 to 8 bytes too.

Error responses (`SLVERR`, `DECERR`) to a read raise an access fault, but a store whose line cannot be read is lost without a report,
and so are errors in answers to writes. See "Bus errors" in [architecture.md](architecture.md).

## Other ports

| Port | Use |
|------|-----|
| `boot_pc` | first address fetched after reset |
| `mtime` | time counter, sampled for `time` and the S-mode timer (Sstc) |
| `irq_msip`, `irq_mtip`, `irq_meip`, `irq_seip` | level-sensitive interrupts from CLINT and PLIC. They may come from any clock domain: each has a synchronizer of two flip-flops |
| `wfi_idle` | high while the core waits in WFI, to save power outside of the core. If the system stops the clock of the core meanwhile, every interrupt input has to start it again, and so has every tick of `mtime` when software uses `stimecmp`: this comparison is made in the core. The clock may only stop while no transfer is under way on the bus and `dbg_clk_req` is low |
| `jtag_tck`, `jtag_tms`, `jtag_tdi`, `jtag_trst_n`, `jtag_tdo`, `jtag_tdo_oe` | JTAG port of `lv_top`. It is sampled with the core clock. `jtag_tdo` changes up to four core clocks after the falling edge of TCK, so the low phase of TCK has to be longer than four core clocks and the delay of pads, cable and probe together; the high phase needs four core clocks. A twentieth of the core clock, 30 MHz at 600 MHz, leaves 10 ns for the delay |
| `dbg_clk_req` | output of `lv_top`: the debug module needs the core clock. It rises with an edge of TCK or `jtag_trst_n` even if the clock stands still, and stays high while a debugger uses the module. It is not synchronous to the clock. The clock has to be back at least three cycles before the next edge of TCK |
| `dbg_rst_n` | reset of the debug module and the JTAG port, only for power-on: a debugger can then stay connected while `rst_n` resets the core |
| `ndmreset` | output: the debugger asks for a reset of the system. The logic that makes `rst_n` has to follow it |
| `trace*`, `perf` | retired instructions, traps, committed stores and event pulses, for simulation |
