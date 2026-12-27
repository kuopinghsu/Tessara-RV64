# RISC-V architecture tests: github.com/riscv/riscv-arch-test, branch act4, in build/dl.  Its framework picks the tests for the
# extensions in sw/archtest/tessara_rv64.yaml, takes the expected results from the reference model (sw/archtest/ref.cpp, Spike set up
# like Tessara-RV64) and makes self-checking programs.  These run here in lockstep with Spike as well.  Needs once, with the tool uv:
#   cd build/dl/riscv-arch-test && uv sync --frozen --no-dev
ACT       := $(BUILD)/dl/riscv-arch-test
ACT_OUT   := $(BUILD)/archtest
ACT_PRIV  := Sm,S,U,SmF,UF,ZicsrF,ZicntrS,ZicntrU,InterruptsU,ExceptionsSm,ExceptionsZc,ExceptionsZaamo,ExceptionsZalrsc
# ACT_EXT: only these test directories, for example ACT_EXT=PMPSm,Sv
ACT_EXT   ?= all
ACT_NA    ?=
ACT_BIN    = cd $(ACT) && .venv/bin
ACT_ARGS  ?= --cosim --mem 64
# stores to address 0: Spike has its debug module there and reports a fault, Tessara-RV64 has nothing there and ignores errors of I/O stores
ACT_SKIP  := pmpsm_cfg_A_tor_zero
# checks itself only: an invalidate drops stores, which the test allows and Spike cannot do because it has no cache
ACT_OWN   := Zicbom-cbo.inval

$(ACT_OUT)/ref: sw/archtest/ref.cpp sim/spike_tessara_rv64.h
	@mkdir -p $(@D)
	@c++ $(SPIKE_CF) $< $(SPIKE_LF) -lfesvr -o $@

# most privileged tests are not in the repository but generated
$(ACT_OUT)/testgen.stamp: sw/archtest/fix_tests.py
	@mkdir -p $(@D)
	@$(ACT_BIN)/testgen testplans -o tests --jobs $(JOBS) --extensions $(ACT_PRIV)
	@python3 sw/archtest/fix_tests.py $(ACT)/tests
	@touch $@

$(ACT_OUT)/tessara_rv64.yaml: $(wildcard sw/archtest/*) $(ACT_OUT)/ref
	@rm -rf $(ACT_OUT)/work; mkdir -p $(ACT_OUT)/work/tessara_rv64      # act does not notice changes of these files
	@printf 'name: tessara_rv64\ncompiler_exe: $(CROSS)gcc\nobjdump_exe: $(CROSS)objdump\nref_model_exe: $(ACT_OUT)/ref\nudb_config: $(ROOT)/sw/archtest/tessara_rv64.yaml\nlinker_script: $(ROOT)/sw/archtest/link.ld\ndut_include_dir: $(ROOT)/sw/archtest\n' > $@
	@sed -nE 's/^.*name: ([A-Za-z0-9]+), .*/\1/p' sw/archtest/tessara_rv64.yaml > $(ACT_OUT)/work/tessara_rv64/extensions.txt

archtest-build: $(ACT_OUT)/tessara_rv64.yaml $(ACT_OUT)/testgen.stamp
	@$(ACT_BIN)/act $(ACT_OUT)/tessara_rv64.yaml --workdir $(ACT_OUT)/work --test-dir tests --jobs $(JOBS) --fast -k \
	  --extensions $(ACT_EXT) $(if $(ACT_NA),--exclude $(ACT_NA))

archtest: $(SIM) archtest-build
	@find $(ACT_OUT)/work/tessara_rv64/elfs -name '*.elf' | grep -v $(ACT_SKIP) | sort > $(ACT_OUT)/list
	@r=0; MAXC=20000000 python3 sim/run_tests.py $(SIM) $(ACT_OUT)/results "$(ACT_ARGS)" $$(grep -v $(ACT_OWN) $(ACT_OUT)/list) || r=1; \
	 if grep -q $(ACT_OWN) $(ACT_OUT)/list; then \
	   python3 sim/run_tests.py $(SIM) $(ACT_OUT)/results "$(filter-out --cosim,$(ACT_ARGS))" $$(grep $(ACT_OWN) $(ACT_OUT)/list) || r=1; fi; exit $$r

.PHONY: archtest archtest-build
