# Directed tests: bugs that were found by other means (Linux, random programs); physical memory protection
DIR_PADS := 0 1 2 3 4 5 6
PMP_SEEDS ?= 1 2 3 4 5 6 7 8
DIR_BIN  := $(foreach p,$(DIR_PADS),$(BUILD)/tests/bogus_fault_$(p).elf) $(BUILD)/tests/late_store.elf $(BUILD)/tests/page_alias.elf \
            $(BUILD)/tests/pmp.elf $(foreach s,$(PMP_SEEDS),$(BUILD)/tests/pmp_rand_$(s).elf)
$(BUILD)/tests/bogus_fault_%.elf: sw/tests/bogus_fault.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zicsr_zifencei -mabi=lp64d -nostdlib -static -DPAD=$* -Tsw/stress/link.ld $< -o $@
$(BUILD)/tests/pmp_rand_%.elf: sw/tests/pmp_rand.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zba_zbb_zicsr_zifencei -mabi=lp64d -nostdlib -static -DSEED=$* -DLOCKS=$$(($* & 1)) -Tsw/stress/link.ld $< -o $@
$(BUILD)/tests/%.elf: sw/tests/%.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zba_zbb_zicsr_zifencei -mabi=lp64d -nostdlib -static -Tsw/stress/link.ld $< -o $@
directed: $(SIM) $(DIR_BIN)
	@python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results "--cosim" $(DIR_BIN)
.PHONY: directed
