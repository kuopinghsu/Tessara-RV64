"""ramulator_cfg.py OUT : the DDR5 memories that sim/ddr5.h knows, as configurations of Ramulator 2 (PYTHONPATH has to contain its python folder).

One YAML file for each speed and device.  sim/ramulator.cpp reads one and sets the channels, ranks, queues, page policy, scheduler and refresh.
"""
import os
import sys

import ramulator as r
from ramulator.export import dict_to_yaml

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
for rate in (3200, 4800, 5600, 6400):
    for speed_bin in "ABC":
        for gb in (8, 16, 24, 32):
            for width in (8, 16):
                org = {"org_preset": "DDR5_%dGb_x%d" % (32 if gb == 24 else gb, width)}
                if gb == 24:                    # not among the presets: rows and density of 24 Gbit
                    org.update(density=24576, row=3 << 15)
                dram = r.dram.DDR5(timing_preset="DDR5_%d%s" % (rate, "AN" if speed_bin == "A" else speed_bin), channel_width=32, **org)
                ctrl = r.controller.GenericDDR(dram=dram, scheduler=r.scheduler.FRFCFSRowHit(), refresh_manager=r.refresh_manager.AllBank(), row_policy=r.row_policy.Open(),
                                               addr_mapper=r.addr_mapper.PassThroughAddrMapper())       # bank, row and column come from sim/ddr5.h
                system = r.memory_system.GenericDRAM(clock_ratio=1, controllers=[ctrl], channel_mapper=r.channel_mapper.PassThroughChannelMapper())
                with open("%s/%d%s_%dGb_x%d.yaml" % (out, rate, speed_bin, gb, width), "w") as f:
                    f.write(dict_to_yaml({"frontend": r.frontend.External(clock_ratio=1).to_config(), "memory_system": system.to_config()}))
