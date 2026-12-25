# CoreMark (EEMBC), 2K performance run.  Sources: build/dl/coremark.  The copy used so far
# has two edits in core_main.c, both outside of the timed part: no error for runs below
# 10 seconds, and one more output line.  The port is in sw/bench/coremark.
CM_SRC   ?= $(BUILD)/dl/coremark
CM_ITER  ?= 10
CM_OUT   := $(BUILD)/coremark
CM_BASE  := -march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei -mabi=lp64d -mcmodel=medany
CM_C     := $(addprefix $(CM_SRC)/,core_list_join.c core_main.c core_matrix.c core_state.c core_util.c) sw/bench/coremark/core_portme.c
# two sets of compiler flags: plain, and the usual benchmark tuning
CM_SETS  := o2 o3
CM_F_o2  := -O2
CM_F_o3  := -O3 -mtune=generic-ooo -funroll-loops -finline-functions -finline-limit=1000 -falign-functions=16 -falign-loops=16
define cm_rule
$(CM_OUT)/coremark_$(1)_$(CM_ITER).elf: $(CM_C) $(CM_SRC)/coremark.h sw/bench/coremark/core_portme.h sw/bench/crt.S sw/bench/rt.c sw/coremark.mk
	@mkdir -p $(CM_OUT)
	@$(CROSS)gcc $(CM_BASE) -O2 -fno-builtin -fno-tree-loop-distribute-patterns -w -c sw/bench/rt.c -o $(CM_OUT)/rt_$(1).o
	@$(CROSS)gcc $(CM_BASE) $(CM_F_$(1)) -fno-common -fno-builtin-printf -w -static -nostdlib -nostartfiles -Wl,--no-warn-rwx-segments -DITERATIONS=$(CM_ITER) \
	  -DCOMPILER_FLAGS='"$(CM_F_$(1))"' -I$(TESTS)/env -I$(CM_SRC) -Isw/bench/coremark -T$(BSRC)/common/test.ld sw/bench/crt.S $(CM_C) $(CM_OUT)/rt_$(1).o -lgcc -o $$@
endef
$(foreach s,$(CM_SETS),$(eval $(call cm_rule,$(s))))
CM_ARGS ?= --cosim
coremark: $(SIM) $(foreach s,$(CM_SETS),$(CM_OUT)/coremark_$(s)_$(CM_ITER).elf)
	@python3 sim/run_coremark.py $(SIM) "$(CM_ARGS)" $(foreach s,$(CM_SETS),$(CM_OUT)/coremark_$(s)_$(CM_ITER).elf)
.PHONY: coremark
