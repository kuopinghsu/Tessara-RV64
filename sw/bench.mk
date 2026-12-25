# Bare-metal benchmarks: kernels from riscv-tests plus a memory micro-benchmark
BENCHES := dhrystone median multiply qsort rsort towers vvadd memcpy mm spmv
BSRC    := $(TESTS)/benchmarks
BOUT    := $(BUILD)/bench
BENCH_CF := -march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei -mabi=lp64d -mcmodel=medany -O2 -fno-common -std=gnu99 \
            -fno-builtin-printf -fno-tree-loop-distribute-patterns -ffast-math -static -nostdlib -nostartfiles -DPREALLOCATE=1 -fpermissive -w \
            -Wl,--no-warn-rwx-segments -I$(TESTS)/env -I$(BSRC)/common
bench_src = $(if $(filter latency,$(1)),sw/bench/latency.c,$(wildcard $(BSRC)/$(1)/*.c))
define bench_rule
$(BOUT)/$(1).elf: $(call bench_src,$(1)) sw/bench/crt.S sw/bench/rt.c sw/bench.mk
	@mkdir -p $(BOUT)
	@$(CROSS)gcc $(BENCH_CF) $(if $(filter latency,$(1)),,-I$(BSRC)/$(1)) -T$(BSRC)/common/test.ld sw/bench/crt.S sw/bench/rt.c $(call bench_src,$(1)) -lgcc -o $$@
endef
$(foreach b,$(BENCHES) latency,$(eval $(call bench_rule,$(b))))
BENCH_ARGS ?= --cosim
bench: $(SIM) $(foreach b,$(BENCHES) latency,$(BOUT)/$(b).elf)
	@python3 sim/run_bench.py $(SIM) $(BOUT) "$(BENCH_ARGS)" $(BENCHES) latency
.PHONY: bench
