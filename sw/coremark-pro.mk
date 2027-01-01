# CoreMark-PRO (EEMBC), nine workloads, one context.  Source: a clone of github.com/eembc/coremark-pro in build/dl/coremark-pro, or the
# Windows Docker image; nothing in it is changed.  The port is in sw/bench/coremark-pro.  The defines and the source lists are those
# of the suite's own makefiles (util/make/gcc64.mak, benchmarks/*/Makefile).  Its licence (LICENSE.md) restricts what scores may be used for.
CMP_LOCAL := $(DL)/coremark-pro
CMP_SRC   ?= $(if $(wildcard $(CMP_LOCAL)),$(CMP_LOCAL),$(or $(CMP_BUNDLED_SRC),$(CMP_LOCAL)))
CMP_SETS  ?= o2
CMP_ARGS  ?= --cosim
CMP_ALL   := cjpeg-rose7-preset core linear_alg-mid-100x100-sp loops-all-mid-10k-sp nnet_test parser-125k radix2-big-64k sha-test zip-test
# CMP_W="sha-test zip-test": only some of them, without a score
CMP_W     ?= $(CMP_ALL)
CMP_OUT   := $(BUILD)/coremark-pro
CMP_B     := $(CMP_SRC)/benchmarks
CMP_F_o2  := -O2
CMP_F_o3  := $(EMB_F_o3)
CMP_DEF   := -DNDEBUG -DHOST_EXAMPLE_CODE=1 -DHAVE_SYS_STAT_H=1 -DGCC_INLINE_MACRO=1 -DNO_RESTRICT_QUALIFIER=1 -DEE_SIZEOF_INT=4 -DEE_SIZEOF_LONG=8 \
             -DEE_SIZEOF_PTR=8 -DEE_PTR_ALIGN=8 -DUSE_SINGLE_CONTEXT=1 -DHAVE_PTHREAD=0 -DUSE_NATIVE_PTHREAD=0 -DFAKE_FILEIO=1 -DTIMER_RES_DIVIDER=1
CMP_CC    := $(CROSS)gcc $(CM_BASE) $(NEWLIB_FLAGS) -std=gnu99 -fsigned-char -fpermissive -w -ffunction-sections -fdata-sections $(CMP_DEF) \
             -I$(CMP_SRC)/mith/include -I$(CMP_SRC)/mith/al/include
CMP_LINK  := -static -nostartfiles -Wl,--gc-sections,--no-warn-rwx-segments -T sw/bench/embench/link.ld
CMP_PORT  := sw/bench/crt.S sw/bench/rt.c sw/bench/coremark-pro/port.c
CMP_DEP   := $(CMP_PORT) sw/bench/embench/link.ld sw/coremark-pro.mk sw/coremark.mk

# sources and extra flags of each workload
CMP_JPG   := $(CMP_B)/consumer_v2/cjpeg
CMP_C_cjpeg-rose7-preset := $(addprefix $(CMP_JPG)/,$(addsuffix .c,bmark_lite bm_lib cdjpeg cjpeg filedata jcapimin jcapistd jccoefct jccolor jcdctmgr jchuff \
  jcinit jcmainct jcmarker jcmaster jcomapi jcparam jcprepct jcsample jdatadst jerror jfdctint jmemansi jmemmgr jutils rdbmp data/Rose256_bmp data/goose_bmp))
CMP_D_cjpeg-rose7-preset := -DUSE_PRESET=1 -DSELECT_PRESET_ID=1 -I$(CMP_JPG) -I$(CMP_JPG)/../common -I$(CMP_JPG)/data
CMP_C_core := $(addprefix $(CMP_B)/core/,core_mith.c core_matrix.c core_list_join.c core_state.c core_util.c core_portme.c)
CMP_D_core := -DUSE_CRC_TABLE=1 -I$(CMP_B)/core
CMP_C_linear_alg-mid-100x100-sp := $(CMP_B)/fp/linpack/linpack.c $(CMP_B)/fp/linpack/ref/inputs_f32.c
CMP_D_linear_alg-mid-100x100-sp := -DUSE_FP32 -I$(CMP_B)/fp/linpack
CMP_C_loops-all-mid-10k-sp := $(CMP_B)/fp/loops/loops.c $(addprefix $(CMP_B)/fp/loops/ref-sp/,1k.c 10k.c 100k.c 1kdot.c 10kdot.c 100kdot.c 100.c 32.c)
CMP_D_loops-all-mid-10k-sp := -DUSE_FP32 -I$(CMP_B)/fp/loops
CMP_C_nnet_test := $(CMP_B)/fp/nnet/nnet.c $(CMP_B)/fp/nnet/ref/letters.c $(CMP_B)/fp/nnet/ref/1letter.c
CMP_D_nnet_test := -I$(CMP_B)/fp/nnet
CMP_C_parser-125k := $(CMP_B)/darkmark/parser/parser.c $(CMP_B)/darkmark/parser/ezxml.c
CMP_D_parser-125k := -DEZXML_NOMMAP=1 -I$(CMP_B)/darkmark/parser
CMP_C_radix2-big-64k := $(CMP_B)/fp/fft_radix2/fft_radix2.c $(addprefix $(CMP_B)/fp/fft_radix2/ref/,2K.c 32K.c 4K.c data3_big.c data4_mid.c data5_small.c)
CMP_D_radix2-big-64k := -I$(CMP_B)/fp/fft_radix2
CMP_C_sha-test := $(CMP_B)/darkmark/sha/sha256.c $(CMP_B)/darkmark/sha/shabench.c
CMP_D_sha-test := -I$(CMP_B)/darkmark/sha
CMP_Z     := $(CMP_B)/darkmark/zip/zlib-1.2.8
CMP_C_zip-test := $(CMP_B)/darkmark/zip/zip_darkmark.c $(addprefix $(CMP_Z)/,adler32.c crc32.c deflate.c infback.c inffast.c inflate.c inftrees.c trees.c zutil.c \
  compress.c uncompr.c gzclose.c gzlib.c)
CMP_D_zip-test := -DMITH_MEMORY_ONLY_VERSION=1 -I$(CMP_Z)

# Each workload twice: NAME.v.elf checks its results (-v1), on Spike in some seconds, or on the core with CMP_VERIFY=core; NAME.p.elf is the
# run that is measured (-v0), on the core in lockstep with Spike.  CMP_ITER: its iterations; the suite asks for at least a second on a real chip.
# One iteration of core, nnet_test and loops-all-mid-10k-sp has 4.8, 1.1 and 0.9 billion instructions, hours of simulation.  Each repeats the same
# work: 10000 rounds, 9 trainings of a network, 100 times each loop.  A part of it is measured, with options of the suite (CMP_S_*), and the cycles are
# scaled by the number of instructions, which Spike counts for the whole.  CMP_FULL=1: the whole on the core, too.
CMP_ITER   ?= 1
CMP_FULL   ?= 0
CMP_S_core := -i100
CMP_S_nnet_test := -n1
CMP_S_loops-all-mid-10k-sp := -l5
CMP_VERIFY ?= spike
CMP_SPIKE  := $(RV)/bin/spike --isa=rv64gc_zba_zbb_zbs_zicond_zicntr_zihpm -m0x80000000:0x4000000
CMP_M_v    := "-v1","-c1","-w1","-i1"
CMP_M_p     = "-v0","-c1","-w1","-i$(CMP_ITER)"$(if $(filter-out 1,$(CMP_FULL)),$(if $(CMP_S_$(1)),$(comma)"-D=$(CMP_S_$(1))"))
comma      := ,
# changed when one of these numbers changes, for the programs that contain them
CMP_NUM    := $(CMP_OUT)/iter_$(CMP_ITER)_$(CMP_FULL)
$(CMP_NUM):
	@mkdir -p $(@D) && rm -f $(CMP_OUT)/iter_* && touch $@
# $(1): flags
define cmp_lib
$(CMP_OUT)/$(1)/mith/ok: $(CMP_DEP)
	@test -f $(CMP_SRC)/mith/src/mith_lib.c || { echo "CoreMark-PRO is not in $(CMP_SRC): git clone https://github.com/eembc/coremark-pro $(CMP_SRC)"; exit 1; }
	@mkdir -p $$(@D)
	@cd $$(@D) && $(CMP_CC) $(CMP_F_$(1)) -c $(CMP_SRC)/mith/src/*.c $(CMP_SRC)/mith/al/src/*.c && touch ok
endef
# $(1): flags, $(2): workload
define cmp_obj
$(CMP_OUT)/$(1)/$(2)/ok: $(CMP_OUT)/$(1)/mith/ok
	@rm -rf $$(@D) && mkdir -p $$(@D)
	@cd $$(@D) && $(CMP_CC) $(CMP_F_$(1)) $(CMP_D_$(2)) -c $(CMP_C_$(2)) && \
	  $(CMP_CC) $(CMP_F_$(1)) $(CMP_D_$(2)) -Dmain=workload_main -c $(CMP_SRC)/workloads/$(2)/$(2).c -o workload_main.o && touch ok
endef
# $(1): flags, $(2): workload, $(3): v or p
define cmp_rule
$(CMP_OUT)/$(1)/$(2).$(3).elf: $(CMP_OUT)/$(1)/$(2)/ok $(CMP_NUM)
	@$(CMP_CC) -O2 -DRT_LIBC -DCMP_ARGS='$$(call CMP_M_$(3),$(2))' -I$(TESTS)/env $(CMP_LINK) $(CMP_PORT) $(CMP_OUT)/$(1)/$(2)/*.o $(CMP_OUT)/$(1)/mith/*.o -lm -o $$@
endef
$(foreach s,o2 o3,$(eval $(call cmp_lib,$(s)))$(foreach w,$(CMP_ALL),$(eval $(call cmp_obj,$(s),$(w)))$(foreach m,v p,$(eval $(call cmp_rule,$(s),$(w),$(m))))))
CMP_ELF   := $(foreach s,$(CMP_SETS),$(foreach w,$(CMP_W),$(CMP_OUT)/$(s)/$(w).v.elf $(CMP_OUT)/$(s)/$(w).p.elf))
coremark-pro-build: $(CMP_ELF)
coremark-pro: $(SIM) $(CMP_ELF)
	@for s in $(CMP_SETS); do echo "CoreMark-PRO, $$s"; CMP_PART="$(if $(filter-out 1,$(CMP_FULL)),$(foreach w,$(CMP_W),$(if $(CMP_S_$(w)),$(w))))" CMP_SPIKE="$(if $(filter core,$(CMP_VERIFY)),,$(CMP_SPIKE))" \
	  python3 sim/run_coremark_pro.py $(SIM) "$(CMP_ARGS)" $(CMP_OUT)/$$s $(CMP_W) || exit 1; done
.PHONY: coremark-pro coremark-pro-build
