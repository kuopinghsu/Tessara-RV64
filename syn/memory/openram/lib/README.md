# SRAM macros of `rtl/lv_top.sv`

Made with OpenRAM for FreePDK45. The core and its layout need only these files; OpenRAM runs again only after a change of
`syn/memory/openram/macros.py` (`make -C syn sram lib`).

| File | Content |
|------|---------|
| `lvram.lib` | timing from circuit simulations: 1.1 V, 25 °C, typical transistors, loads of 10 and 60 fF |
| `lvram.lef` | outline, pins, blocked layers |
| `lvram.v` | empty Verilog modules with the ports |
| `gds/*.gds.gz` | layouts |

| Macro | Words x bits | Ports | Size, um | Data after the falling edge, 10 / 60 fF | Kept after the rising edge |
|---|---|---|---|---|---|
| `lvram_ic_tag` | 64 x 224 | 1RW | 733.31 x 164.51 | 0.64 / 0.74 ns | 0.39 ns |
| `lvram_dc_tag` | 64 x 80 | 1RW | 278.40 x 133.43 | 0.49 / 0.59 ns | 0.38 ns |
| `lvram_dc_dat` | 256 x 128 | 1RW | 464.42 x 227.66 | 0.84 / 0.94 ns | 0.50 ns |
| `lvram_stlb` | 128 x 280 | 1RW | 893.58 x 261.67 | 0.83 / 0.93 ns | 0.45 ns |
| `lvram_btb` | 512 x 59 | 1R1W | 388.00 x 244.05 | 0.84 / 0.95 ns | 0.52 ns |
| `lvram_bht` | 2048 x 8 | 1R1W | 232.65 x 299.13 | 0.74 / 0.84 ns | 0.50 ns |
| `lvram_tage` | 512 x 16 | 1R1W | 229.72 x 163.93 | 0.58 / 0.68 ns | 0.44 ns |

* `clk0`, `csb0`, `web0`, `wmask0`, `addr0`, `din0`, `dout0`: read and write port of a macro with one port. With two ports, port 0
  writes and port 1 reads (`clk1`, `csb1`, `addr1`, `dout1`). `csb` and `web` are active low.
* Inputs are sampled at the rising clock edge. The data arrive after the falling edge, by the time in the table, and are lost
  after the next rising edge.
* The clock may be high for less than half of the period, but not for less than 0.6 ns: `lvram_bht` reads wrong data with 0.5 ns. All macros were
  simulated at a period of 1.667 ns with 0.6 ns high and 10 fF, and at 2.4 ns with equal halves and both loads.
* Setup and hold times (0.1 ns), input capacitances (5 fF, clock 25 fF) in `lvram.lib` are assumptions the simulations worked with, not measured limits.
