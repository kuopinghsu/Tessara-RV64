# Interfaces of the core

Top level: `rtl/lv_core.sv`. Types and sizes: `rtl/lv_pkg.sv`. `rtl/lv_top.sv` is the core together with its
memories, made with OpenRAM; it has the same ports without the SRAM and trace ports.

## SRAM ports

The core holds no large memory. Every array is a pair of ports on `lv_core`:
`sram_<name>_req` (driven by the core) and `sram_<name>_rd` (read data).

| Port     | Macros | Words x bits | Type | Write mask        | Holds |
|----------|--------|--------------|------|-------------------|-------|
| `ic_tag` | 1      | 64 x 224     | 1RW  | per way (28 bits) | I-cache tags, 8 ways side by side |
| `ic_dat` | 8      | 256 x 128    | 1RW  | none              | I-cache data, `[way]`, address = {set, 16-byte beat} |
| `dc_tag` | 2      | 64 x 80      | 1RW  | per way (20 bits) | D-cache tags without their lowest 8 bits, `[copy]`, one copy for each load port |
| `dc_dat` | 2 x 4  | 256 x 128    | 1RW  | per byte          | D-cache data, `[copy][way]`, address = {set, 16-byte beat} |
| `stlb`   | 1      | 128 x 280    | 1RW  | per way (70 bits) | second-level TLB, 4 ways |
| `btb`    | 2      | 512 x 59     | 1R1W | none              | branch targets, `[way]` |
| `bht`    | 1      | 2048 x 8     | 1R1W | per 2-bit counter | branch direction counters |
| `tage`   | 4      | 512 x 16     | 1R1W | none              | tagged branch direction tables, `[table]` |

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
`lv_pkg`; the port widths follow. The number of I-cache ways and of BTB sets can also be
set on the command line (`+define+LV_IC_WAYS=4`, `+define+LV_BTB_SETS=256`), as can the number of
rename checkpoints, issue queue entries and load queue entries (`LV_NSNAP`, `LV_IQ_INT`, `LV_IQ_MEM`,
`LV_LQ_N`). Checkpoints and load queue entries must be powers of two. The cache ways must stay at 4 KiB or below
(64 sets x 64 bytes), because the caches are indexed with untranslated address bits.

## Floating-point unit

`rtl/lv_fpu_if.sv` connects the core to a floating-point unit. The latency of every
operation class is a separate number for single and double precision:

| Macro (default)                              | Operations |
|----------------------------------------------|------------|
| `LV_FP_LAT_FMA_S` (4), `LV_FP_LAT_FMA_D` (5)   | add, subtract, multiply, fused multiply-add |
| `LV_FP_LAT_CONV_S` (3), `LV_FP_LAT_CONV_D` (3) | conversions |
| `LV_FP_LAT_MISC_S` (2), `LV_FP_LAT_MISC_D` (2) | sign injection, min/max, compare, classify, moves |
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
* Single-precision values are NaN-boxed in 64 bits.
* Flushes are handled by the core; `div_kill` aborts a running divide.

## Memory bus

One AXI4 master, 128-bit data, 40-bit address, 4-bit ID.

| ID (`[3:2]`) | Traffic | Bursts |
|--------------|---------|--------|
| 00 | D-cache fills and write-backs | 4 beats of 16 bytes; fills are WRAP (critical beat first) |
| 01 | I-cache fills                 | 4 beats of 16 bytes, WRAP |
| 10 | uncached accesses             | 1 beat, naturally aligned |

Fills with different IDs may complete in any order. Memory below `0x8000_0000` is
uncached and strongly ordered I/O; `0x8000_0000` up to the `dram_end` input is
cacheable; anything else raises an access fault.

## Other ports

| Port | Use |
|------|-----|
| `boot_pc` | first address fetched after reset |
| `mtime` | time counter, sampled for `time` and the S-mode timer (Sstc) |
| `irq_msip`, `irq_mtip`, `irq_meip`, `irq_seip` | level-sensitive interrupts from CLINT and PLIC |
| `wfi_idle` | high while the core waits in WFI; can gate the clock outside of the core |
| `trace*`, `perf` | retired instructions, traps, committed stores and event pulses, for simulation |
