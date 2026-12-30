# RISC-V ISA tests (sources: riscv-tests, unpacked in build/dl)
TESTS  := $(DL)/riscv-tests/src
ISA_P  := rv64ui rv64um rv64ua rv64uf rv64ud rv64uc rv64mi rv64si rv64uzba rv64uzbb rv64uzbs
ISA_V  := rv64ui rv64um rv64ua rv64uf rv64ud rv64uc rv64uzba rv64uzbb rv64uzbs
isa_s   = $(patsubst $(TESTS)/isa/%.S,$(BUILD)/isa/$(1)/%,$(foreach d,$(2),$(wildcard $(TESTS)/isa/$(d)/*.S)))
# Not applicable: ma_data needs misaligned accesses in hardware (this core traps,
# firmware emulates).
ISA_NA  := $(BUILD)/isa/p/rv64ui/ma_data $(BUILD)/isa/v/rv64ui/ma_data
ISA_BIN := $(filter-out $(ISA_NA),$(call isa_s,p,$(ISA_P)) $(call isa_s,v,$(ISA_V)))
ISA_CF := -march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei -mabi=lp64d -static -mcmodel=medany -fvisibility=hidden \
          -nostdlib -nostartfiles -Wl,--no-warn-rwx-segments -I$(TESTS)/isa/macros/scalar $(BAREMETAL_CPPFLAGS)

$(BUILD)/isa/p/%: $(TESTS)/isa/%.S
	@mkdir -p $(@D)
	@$(CROSS)gcc $(ISA_CF) -I$(TESTS)/env/p -T$(TESTS)/env/p/link.ld $< -o $@

$(BUILD)/isa/v/%: $(TESTS)/isa/%.S
	@mkdir -p $(@D)
	@$(CROSS)gcc $(ISA_CF) -std=gnu99 -O2 -DENTROPY=0x5eed -I$(TESTS)/env/v -T$(TESTS)/env/v/link.ld \
	  $(TESTS)/env/v/entry.S $(TESTS)/env/v/string.c $(TESTS)/env/v/vm.c $< -o $@

isa-build: $(ISA_BIN)

ISA_ARGS ?= --cosim
isa: $(SIM)
	@$(MAKE) --no-print-directory -j$(JOBS) isa-build
	@python3 sim/run_tests.py $(SIM) $(BUILD)/isa/results "$(ISA_ARGS)" $(ISA_BIN)

.PHONY: isa isa-build
