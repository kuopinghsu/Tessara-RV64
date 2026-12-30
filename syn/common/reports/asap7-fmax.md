# ASAP7/FakeRAM synthesis timing

| Issue width | D-cache | Worst setup slack at 500 ps | Minimum period | Estimated Fmax |
|---:|---:|---:|---:|---:|
| 1 | 16 KiB | −677.993 ps | 1,177.993 ps | **848.902 MHz** |
| 2 | 16 KiB | −677.993 ps | 1,177.993 ps | **848.902 MHz** |
| 4 | 32 KiB | −762.095 ps | 1,262.095 ps | 792.334 MHz |

The 1- and 2-issue cores share the worst setup path into the FPU conversion
unit. Both report +0.007 ps setup slack at 1,178 ps. The 4-issue core
reports +0.005 ps at 1,262.1 ps.

Yosys 0.52 mapped `lv_top` with the ASAP7 RVT TT NLDM standard-cell models at
0.70 V and 25 °C. OpenSTA 2.7.0 used an ideal clock, zero wire parasitics and
zero I/O delay. SRAMs used the [FakeRAM timing proxies](../../memory/fakeram/README.md).
All three variants were setup-path limited. Each estimate derives from the
larger of the setup-limited period and the 157 ps SRAM minimum period.
[ASAP7 platform and library revision](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts/tree/e6d1da77a540ea5a06ab35155dd2dccda34c57bf/flow/platforms/asap7)

```bash
for issue in 1 2 4; do
  make -C syn synth PLATFORM=asap7 PDK=/absolute/path/to/asap7 ISSUE="$issue" PS=500
done
```

OpenSTA reports are written to `syn/build/asap7/synth_i{1,2,4}_500ps/timing.txt`.
