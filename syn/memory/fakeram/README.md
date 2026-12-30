# ASAP7 FakeRAM timing models

`timing.py` reads the FakeRAM and FakeRegfile NLDM Liberty files in the
OpenROAD-flow-scripts ASAP7 platform. It generates Verilog black boxes and
Liberty views for the seven SRAM interfaces of `lv_top`. Each interface uses
a same-depth timing proxy. For separate read and write ports, the adapter
takes the larger value from that proxy and the `fakeregfile_128x64` model
for each timing and capacitance parameter.

The generated views use FakeRAM rising-edge clock-to-output delay and preserve
the core's separate clock, address and write-mask pins where present. They
carry abstract timing and capacitance data for synthesis STA. Physical
implementation requires an SRAM compiler or a banked macro implementation
with matching port semantics and characterized layout views.
