# Embench-IoT, speed: each program's time against that of a Cortex-M4, the geometric mean is the score.  Source: a clone of
# github.com/embench/embench-iot in build/dl/embench-iot; its history has both versions.  EMB_VER=2.0: 19 programs with integers
# (the last commit so far); EMB_VER=1.0: 19 programs, 4 of them with floating point.  EMB_SETS: which compiler flags,
# -O2 as on the reference platform, and the two other sets of CoreMark.
EMB_SRC     ?= $(DL)/embench-iot
EMB_VER     ?= 2.0
EMB_SETS    ?= o2
EMB_ARGS    ?= --cosim
EMB_REF_2.0 := 09c2ed8c3b7008c95d08b038de4a3f6dc103ed70
EMB_REF_1.0 := 0466a18e4f6b47e19598d7c6ba72916d54b68f65
EMB_BOTH    := aha-mont64 crc32 edn huffbench matmult-int nettle-aes nettle-sha256 nsichneu picojpeg qrduino sglib-combined slre statemate ud wikisort
EMB_P_2.0   := $(sort $(EMB_BOTH) depthconv md5sum tarfind xgboost)
EMB_P_1.0   := $(sort $(EMB_BOTH) cubic minver nbody st)
EMB_OUT     := $(BUILD)/embench/$(EMB_VER)
EMB_S       := $(EMB_OUT)/src
# scale 1: the work of 4 million cycles of the reference; everything runs once before it is measured, to fill the caches
EMB_CPP     := -DWARMUP_HEAT=1 -DGLOBAL_SCALE_FACTOR=1 -DCPU_MHZ=1 -I$(EMB_S)/support
# the reference was compiled as gnu17; in C23, the default since GCC 15, wikisort's own type bool is an error
EMB_SEC     := -std=gnu17 -ffunction-sections -fdata-sections
EMB_F_o2    := -O2
# tuning for generic-ooo copies small blocks with misaligned accesses, even with -mstrict-align; the core leaves them to an exception
# handler, and there is none here.  The P600 series is out of order, too, and has the same rule
EMB_F_o3    := $(subst generic-ooo,sifive-p600-series,$(CM_F_o3))
EMB_LINK    := $(CROSS)gcc $(CM_BASE) $(NEWLIB_FLAGS) -static -nostartfiles -Wl,--gc-sections,--no-warn-rwx-segments -T sw/bench/embench/link.ld
EMB_PORT    := sw/bench/crt.S sw/bench/rt.c sw/bench/embench/boardsupport.c
EMB_DEP     := $(EMB_S)/ok $(EMB_PORT) sw/bench/embench/link.ld sw/embench.mk sw/coremark.mk
$(EMB_S)/ok:
	@git -C $(EMB_SRC) cat-file -e $(EMB_REF_$(EMB_VER)) 2>/dev/null || { echo "Embench-IoT $(EMB_VER) is not in $(EMB_SRC): git clone https://github.com/embench/embench-iot $(EMB_SRC)"; exit 1; }
	@mkdir -p $(EMB_S) && git -C $(EMB_SRC) archive $(EMB_REF_$(EMB_VER)) src support baseline-data | tar xf - -C $(EMB_S) && touch $@
# $(1): flags, $(2): program.  The compiler's C library is newlib, as on the reference platform
define emb_rule
$(EMB_OUT)/$(1)/$(2).elf: $(EMB_DEP)
	@mkdir -p $$(@D)
	@$(EMB_LINK) $(EMB_F_$(1)) $(EMB_SEC) -w $(EMB_CPP) -DRT_LIBC -I$(TESTS)/env $(EMB_PORT) $(EMB_S)/support/main.c $(EMB_S)/support/beebsc.c $(EMB_S)/src/$(2)/*.c -lm -o $$@
endef
$(foreach s,o2 o3,$(foreach p,$(EMB_P_$(EMB_VER)),$(eval $(call emb_rule,$(s),$(p)))))
# Clang compiles the programs, everything else and the link are those of GCC
EMB_INC     ?= $(RV)/riscv64-unknown-elf/include
define emb_clang
$(EMB_OUT)/clang/$(1).elf: $(EMB_DEP)
	@mkdir -p $$(@D)/$(1)
	@for c in $(EMB_S)/support/main.c $(EMB_S)/support/beebsc.c $(EMB_S)/src/$(1)/*.c; do \
	  $(CM_CLANG) -fhosted $(EMB_SEC) $(EMB_CPP) -isystem $(EMB_INC) -c $$$$c -o $$(@D)/$(1)/$$$$(basename $$$$c .c).o || exit 1; done
	@$(EMB_LINK) -O2 $(EMB_SEC) -w -DRT_LIBC -I$(TESTS)/env $(EMB_PORT) $(EMB_OUT)/clang/$(1)/*.o -lm -o $$@
endef
$(foreach p,$(EMB_P_$(EMB_VER)),$(eval $(call emb_clang,$(p))))
EMB_ELF := $(foreach s,$(EMB_SETS),$(addprefix $(EMB_OUT)/$(s)/,$(addsuffix .elf,$(EMB_P_$(EMB_VER)))))
embench-build: $(EMB_ELF)
embench: $(SIM) $(EMB_ELF)
	@python3 sim/run_embench.py $(SIM) "$(EMB_ARGS)" $(EMB_S)/baseline-data/speed.json $(addprefix $(EMB_OUT)/,$(EMB_SETS))
.PHONY: embench embench-build
