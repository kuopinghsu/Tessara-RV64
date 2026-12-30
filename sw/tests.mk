# Directed tests: bugs that were found by other means (Linux, random programs); physical memory protection; what the branch prediction learns; loads that need the data of a store
DIR_PADS := 0 1 2 3 4 5 6
PMP_SEEDS ?= 1 2 3 4 5 6 7 8
# the numbers of events and the cycles that they expect are for the default sizes
PMU_BIN  := $(if $(strip $(BTB)$(SQ)$(SB)$(ROB)$(OOO)$(DEFS)),,$(BUILD)/tests/pmu.elf $(BUILD)/tests/bpred.elf $(BUILD)/tests/fwd_time.elf $(BUILD)/tests/fwd_cnt.elf)
DIR_BIN  := $(foreach p,$(DIR_PADS),$(BUILD)/tests/bogus_fault_$(p).elf) $(BUILD)/tests/late_store.elf $(BUILD)/tests/page_alias.elf $(BUILD)/tests/fwd.elf $(BUILD)/tests/dc_ways$(if $(strip $(DC))$(if $(strip $(DEFS)),,1),_$(DC_KIB)).elf \
            $(BUILD)/tests/cbo_err.elf $(BUILD)/tests/pmp.elf $(BUILD)/tests/fs_off.elf $(BUILD)/tests/fp_x0.elf $(BUILD)/tests/zfhmin.elf $(BUILD)/tests/fence_csr.elf $(BUILD)/tests/svinval.elf $(BUILD)/tests/cboz.elf $(BUILD)/tests/svnapot.elf $(BUILD)/tests/mem3.elf $(BUILD)/tests/eight.elf $(BUILD)/tests/svpbmt.elf $(BUILD)/tests/zkt.elf $(BUILD)/tests/hpm.elf $(PMU_BIN) $(BUILD)/tests/instret.elf $(BUILD)/tests/bad_addr.elf $(BUILD)/tests/ptrmask.elf $(foreach s,$(PMP_SEEDS),$(BUILD)/tests/pmp_rand_$(s).elf)
$(BUILD)/tests/bogus_fault_%.elf: sw/tests/bogus_fault.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zicsr_zifencei -mabi=lp64d -nostdlib -static -DPAD=$* -Tsw/stress/link.ld $< -o $@
$(BUILD)/tests/pmp_rand_%.elf: sw/tests/pmp_rand.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zba_zbb_zicsr_zifencei -mabi=lp64d -nostdlib -static -DSEED=$* -DLOCKS=$$(($* & 1)) -Tsw/stress/link.ld $< -o $@
# the number of ways, or, if DEFS= may have changed it, only that it is the same for all sets
$(BUILD)/tests/dc_ways_%.elf: sw/tests/dc_ways.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zba_zbb_zicsr_zifencei -mabi=lp64d -nostdlib -static -DWAYS=$(DC_W_$*) -Tsw/stress/link.ld $< -o $@
$(BUILD)/tests/%.elf: sw/tests/%.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zba_zbb_zicsr_zifencei -mabi=lp64d -nostdlib -static -Tsw/stress/link.ld $< -o $@
# conditions of the profile RVB23 that no other test looks at, see docs/architecture.md
DIR_BIN  += $(foreach t,hints lrsc ptebits asid smode strap sstc,$(BUILD)/tests/$(t).elf)
# these are not compared with Spike: it knows no bus errors, no caches and no memory types, and it may choose another one of two allowed translations
DIR_OWN  := $(BUILD)/tests/bus_err.elf $(BUILD)/tests/superpage.elf $(BUILD)/tests/cbo.elf $(BUILD)/tests/svpbmt_own.elf $(BUILD)/tests/lrsc_own.elf $(BUILD)/tests/asid_own.elf $(BUILD)/tests/patch.elf
$(BUILD)/tests/svpbmt_own.elf $(BUILD)/tests/lrsc_own.elf $(BUILD)/tests/asid_own.elf: $(BUILD)/tests/%_own.elf: sw/tests/%.S sw/stress/link.ld
	@mkdir -p $(@D)
	@$(CROSS)gcc -march=rv64gc_zba_zbb_zicsr_zifencei -mabi=lp64d -nostdlib -static -DOWN -Tsw/stress/link.ld $< -o $@
# lines that share a way of the D-cache, stores that meet an entry just being written, and both at once: what happens depends on the time that the memory needs
SAME_LAT := 1 5 10 15 20 25 40
SAME_BIN := $(BUILD)/tests/same_way.elf $(BUILD)/tests/store_join.elf $(BUILD)/tests/join_evict.elf
# a line that is written back again while its first write is open, and accesses past the cache to a line that is being written back: slow answers, a bus that swaps writes, a bus that
# takes few addresses
EVICT_OPT := --wlat_150 --mix_--wlat_150 --lat_5_--mix_--wlat_60 --rand_--mix_--wlat_40_--awhold_60
# error answers to writes, of lines and past the cache: the core goes on as if nothing had happened
WERR_BIN  := $(BUILD)/tests/cbo_evict.elf $(BUILD)/tests/svpbmt.elf $(BUILD)/tests/cbo_err.elf
directed: $(SIM) $(DIR_BIN) $(DIR_OWN) $(BUILD)/tests/bus_retry.elf $(SAME_BIN) $(BUILD)/tests/cbo_evict.elf
	@python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results "--cosim" $(DIR_BIN)
	@for l in $(SAME_LAT); do python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results_lat$$l "--cosim --lat $$l" $(SAME_BIN) || exit 1; done
	@$(foreach o,$(EVICT_OPT),python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results$(o) "--cosim $(subst _, ,$(o))" $(BUILD)/tests/cbo_evict.elf $(BUILD)/tests/svpbmt.elf &&) true
	@python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results "--errline 0x80100000" $(DIR_OWN)
	@python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results "--errline 0x80100000 --errn 5" $(BUILD)/tests/bus_retry.elf
	@python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results_werr "--cosim --werr --mix" $(WERR_BIN)
.PHONY: directed

# every CSR address in M, S and U mode, with counters, floating point and traps of satp on and off: read, write patterns, read back
CSR_SEED ?= 1
CSR_BIN  := $(foreach k,0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15,$(BUILD)/tests/csr_$(k).elf)
$(CSR_BIN): $(BUILD)/tests/csr_%.elf: sw/stress/gen_csr.py sw/stress/link.ld
	@mkdir -p $(@D)
	@python3 sw/stress/gen_csr.py $$(($* * 256)) $$(($* * 256 + 255)) $$(($(CSR_SEED) + $*)) > $(@:.elf=.S)
	@$(CROSS)gcc -march=rv64gc_zicsr_zifencei -mabi=lp64d -nostdlib -static -Wl,--no-warn-rwx-segments -Tsw/stress/link.ld $(@:.elf=.S) -o $@
csr: $(SIM) $(CSR_BIN)
	@MAXC=20000000 JOBS=$(JOBS) python3 sim/run_tests.py $(SIM) $(BUILD)/tests/results "--cosim" $(CSR_BIN)
.PHONY: csr

# debugging over JTAG: registers, memory, steps, breakpoints, reset; random programs that are stopped at any place
JTAG_SEEDS ?= 1 2 3 4 5 6
JTAG_RND   := $(foreach s,$(JTAG_SEEDS),$(BUILD)/tests/rnd_$(s).elf)
$(JTAG_RND): $(BUILD)/tests/rnd_%.elf: sw/stress/gen.py sw/stress/link.ld
	@mkdir -p $(@D)
	@python3 sw/stress/gen.py $* > $(@:.elf=.S)
	@$(CROSS)gcc -march=rv64gc -Wa,-march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei_zcb_zimop_zcmop_zawrs_zfa_zfhmin_zicbom_zicboz_sstc_svinval \
	  -mabi=lp64d -mcmodel=medany -nostdlib -static -Wl,--no-warn-rwx-segments -Tsw/stress/link.ld $(@:.elf=.S) -o $@
jtag: $(SIM) $(BUILD)/tests/jtag.elf $(JTAG_RND)
	@JOBS=$(JOBS) python3 sim/jtag_test.py $(SIM) $(BUILD)/tests $(JTAG_RND)
.PHONY: jtag
