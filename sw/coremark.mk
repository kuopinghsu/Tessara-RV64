# CoreMark (EEMBC), 2K performance run. Sources: build/dl/coremark or the Windows Docker image. The copy used for the reference results
# has two edits in core_main.c, both outside of the timed part: no error for runs below
# 10 seconds, and one more output line.  The port is in sw/bench/coremark.
CM_LOCAL := $(DL)/coremark
CM_SRC   ?= $(if $(wildcard $(CM_LOCAL)),$(CM_LOCAL),$(or $(CM_BUNDLED_SRC),$(CM_LOCAL)))
CM_ITER  ?= 10
CM_OUT   := $(BUILD)/coremark
CM_BASE  := -march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei -mabi=lp64d -mcmodel=medany
CM_C     := $(addprefix $(CM_SRC)/,core_list_join.c core_main.c core_matrix.c core_state.c core_util.c) sw/bench/coremark/core_portme.c
# two sets of flags for GCC: plain, and the usual benchmark tuning
CM_SETS  := o2 o3
CM_F_o2  := -O2
CM_F_o3  := -O3 -mtune=generic-ooo -funroll-loops -finline-functions -finline-limit=1000 -falign-functions=16 -falign-loops=16
define cm_rule
$(CM_OUT)/coremark_$(1)_$(CM_ITER).elf: $(CM_C) $(CM_SRC)/coremark.h sw/bench/coremark/core_portme.h sw/bench/crt.S sw/bench/rt.c sw/coremark.mk
	@mkdir -p $(CM_OUT)
	@$(CROSS)gcc $(CM_BASE) $(BAREMETAL_CPPFLAGS) -O2 -fno-builtin -fno-tree-loop-distribute-patterns -w -c sw/bench/rt.c -o $(CM_OUT)/rt_$(1).o
	@$(CROSS)gcc $(CM_BASE) $(CM_F_$(1)) -fno-common -fno-builtin-printf -w -static -nostdlib -nostartfiles -Wl,--no-warn-rwx-segments -DITERATIONS=$(CM_ITER) \
	  -DCOMPILER_FLAGS='"$(CM_F_$(1))"' $(BAREMETAL_CPPFLAGS) -I$(TESTS)/env -I$(CM_SRC) -Isw/bench/coremark -T$(BSRC)/common/test.ld sw/bench/crt.S $(CM_C) $(CM_OUT)/rt_$(1).o -lgcc -o $$@
endef
$(foreach s,$(CM_SETS),$(eval $(call cm_rule,$(s))))
# The third set is for Clang with the RISC-V target, which the one of Xcode does not have.  CLANG=path for another one, CLANG= to
# leave the set out.  The tuning for the P670 mainly unrolls more loops.  Start code, rt.c and the link are those of GCC.
CLANG      ?= $(firstword $(wildcard /opt/homebrew/opt/llvm/bin/clang /usr/local/opt/llvm/bin/clang) clang)
CM_F_clang := -O3 -mllvm -inline-threshold=1000 -mtune=sifive-p670
CM_CLANG   := $(CLANG) --target=riscv64-unknown-elf $(CM_BASE) $(CM_F_clang) -ffreestanding -fno-common -fno-builtin-printf -w
CM_CL_O    := $(CM_OUT)/clang_$(CM_ITER)
$(CM_OUT)/coremark_clang_$(CM_ITER).elf: $(CM_C) $(CM_SRC)/coremark.h sw/bench/coremark/core_portme.h sw/bench/crt.S sw/bench/rt.c sw/coremark.mk
	@mkdir -p $(CM_CL_O)
	@$(CROSS)gcc $(CM_BASE) $(BAREMETAL_CPPFLAGS) -O2 -fno-builtin -fno-tree-loop-distribute-patterns -w -c sw/bench/rt.c -o $(CM_CL_O)/rt.o
	@for c in $(CM_C); do $(CM_CLANG) -DITERATIONS=$(CM_ITER) -DCOMPILER_FLAGS='"$(CM_F_clang)"' -I$(TESTS)/env -I$(CM_SRC) -Isw/bench/coremark \
	  -c $$c -o $(CM_CL_O)/$$(basename $$c .c).o || exit 1; done
	@$(CROSS)gcc $(CM_BASE) -static -nostdlib -nostartfiles -Wl,--no-warn-rwx-segments -I$(TESTS)/env -T$(BSRC)/common/test.ld sw/bench/crt.S \
	  $(patsubst %.c,$(CM_CL_O)/%.o,$(notdir $(CM_C))) $(CM_CL_O)/rt.o -lgcc -o $@
# does this Clang know the target and the flags?  Only asked for this goal
ifneq ($(filter coremark,$(MAKECMDGOALS)),)
  ifeq ($(if $(CLANG),$(shell $(CM_CLANG) -x c -c /dev/null -o /dev/null 2>/dev/null && echo yes)),yes)
    CM_SETS += clang
  else
    $(info CoreMark without the Clang build: no Clang with RISC-V and these flags, see CLANG in sw/coremark.mk)
  endif
endif
CM_ARGS ?= --cosim
coremark: $(SIM) $(foreach s,$(CM_SETS),$(CM_OUT)/coremark_$(s)_$(CM_ITER).elf)
	@KANATA="$(KANATA)" python3 sim/run_coremark.py $(SIM) "$(CM_ARGS)" $(foreach s,$(CM_SETS),$(CM_OUT)/coremark_$(s)_$(CM_ITER).elf)
.PHONY: coremark
