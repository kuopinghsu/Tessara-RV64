# Bare-metal benchmarks: kernels from riscv-tests plus a memory micro-benchmark
BENCHES := dhrystone median multiply qsort rsort towers vvadd memcpy mm spmv
BSRC    := $(TESTS)/benchmarks
OWN     := latency membw capacity stlf fp
BOUT    := $(BUILD)/bench
BENCH_CF := -march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei -mabi=lp64d -mcmodel=medany -O2 -fno-common -std=gnu99 \
            -fno-builtin-printf -fno-tree-loop-distribute-patterns -ffast-math -static -nostdlib -nostartfiles -DPREALLOCATE=1 -fpermissive -w \
            -Wl,--no-warn-rwx-segments -I$(TESTS)/env -I$(BSRC)/common -Isw/include $(BAREMETAL_CPPFLAGS)
bench_src = $(if $(filter $(OWN),$(1)),sw/bench/$(1).c,$(wildcard $(BSRC)/$(1)/*.c))
define bench_rule
$(BOUT)/$(1).elf: $(call bench_src,$(1)) $(BSRC)/common/test.ld $(TESTS)/env/encoding.h sw/bench/crt.S sw/bench/rt.c sw/bench.mk
	@mkdir -p $(BOUT)
	@$(CROSS)gcc $(BENCH_CF) $(if $(filter $(OWN),$(1)),,-I$(BSRC)/$(1)) -T$(BSRC)/common/test.ld sw/bench/crt.S sw/bench/rt.c $(call bench_src,$(1)) -lgcc -o $$@
endef
$(foreach b,$(BENCHES) $(OWN),$(eval $(call bench_rule,$(b))))
BENCH_ARGS ?= --cosim
bench-build: $(foreach b,$(BENCHES) $(OWN),$(BOUT)/$(b).elf)
bench: $(SIM) bench-build
	@python3 -u sim/run_bench.py $(SIM) $(BOUT) "$(BENCH_ARGS)" $(BENCHES) $(OWN)
# pictures stored in rows and in tiles: the DDR5 model alone, then the core; needs DDR5=... for DDR5 memory behind the core
$(BOUT)/tile_%.elf: sw/bench/tile.c sw/bench/crt.S sw/bench/rt.c sw/bench.mk
	@mkdir -p $(BOUT)
	@$(CROSS)gcc $(BENCH_CF) -DTILED=$* -T$(BSRC)/common/test.ld sw/bench/crt.S sw/bench/rt.c sw/bench/tile.c -lgcc -o $@
ddr5-tile:
	@mkdir -p $(BUILD)/ddr
	@c++ -std=c++17 -O2 -Wall -Wextra -o $(BUILD)/ddr/ddr5_tile sim/ddr5_tile.cpp && $(BUILD)/ddr/ddr5_tile
tile: $(SIM) $(BOUT)/tile_0.elf $(BOUT)/tile_1.elf
	@for t in 0 1; do echo "TILED=$$t"; $(SIM) --mem 16 --stats --max 60000000 $(BOUT)/tile_$$t.elf | grep -a "TILE\|BENCH\|FAIL\|DDR5\|line reads\|read latency"; done
.PHONY: bench bench-build ddr5-tile tile
