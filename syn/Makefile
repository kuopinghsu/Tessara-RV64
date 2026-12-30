# Memories, synthesis and layout.  make -C syn <target>; every target runs a script that says more in its first lines.
SYNDIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
ROOT   := $(abspath $(SYNDIR)/..)
BUILD  := $(SYNDIR)/build
include $(ROOT)/docker/common.mk
.DEFAULT_GOAL := help

ifneq ($(SYN_NATIVE),1)
include $(SYNDIR)/docker.mk
else
RTL    ?= $(ROOT)/rtl
RTL_SOURCES := $(addprefix $(RTL)/,$(shell cat $(RTL)/files.f) lv_top.sv)

# The core: ISSUE=1, 2 or 4 instructions per cycle, 4 without it, and the options BTB= SQ= SB= ROB= OOO= DC= as in the main Makefile (docs/benchmarks.md).
# Every core has its own results: build/synth_i4 and build/pnr_i4 for the default one, build/synth_i1, build/pnr_i2_r32 ... for the others
ISSUE  ?= 4
ifeq ($(filter 1 2 4,$(ISSUE)),)
  $(error ISSUE=$(ISSUE): the core has 1, 2 or 4 issues)
endif
include $(SYNDIR)/variant.mk
export ISSUE BTB SQ SB ROB OOO DC

PS     ?= 500
JOBS   ?= 4
MACROS ?=
FROM   ?= netlist
TO     ?= drc
SYN    ?= $(BUILD)/synth$(VARIANT)
OUT    ?= $(BUILD)/pnr$(VARIANT)
# the models of the memory macros: synthesis works without them, with assumed timing; the layout needs them
SRAM   ?= $(SYNDIR)/lib
IMAGE  ?= ghcr.io/librelane/librelane:3.0.4

.PHONY: help check tools sram sram-status lib synth pnr compare
help:
	@echo 'make -C syn check         is everything here that this computer needs?  (macOS, Linux, Windows)'
	@echo 'make -C syn tools         gets the Docker images'
	@echo 'make -C syn synth         synthesis of lv_top, core and memories        ISSUE=1|2|4, PS=$(PS) (clock period in ps), JOBS=$(JOBS)'
	@echo 'make -C syn pnr           layout of lv_top, needs the macros in syn/lib ISSUE=1|2|4, FROM=$(FROM) TO=$(TO), PERIOD_PS='
	@echo 'make -C syn compare       netlist of the layout against the synthesis   ISSUE=1|2|4'
	@echo 'make -C syn sram          OpenRAM macros and their circuit simulation   MACROS="lvram_bht ..." (all), JOBS=$(JOBS), FORCE=1'
	@echo 'make -C syn sram-status   which macros are finished'
	@echo 'make -C syn lib           finished macros -> syn/lib'
	@echo 'Results of this core (ISSUE=$(ISSUE)): $(SYN), $(OUT)'

check:
	@bash $(SYNDIR)/check.sh
tools:
	docker image inspect $(IMAGE) > /dev/null 2>&1 || docker pull $(IMAGE)
	docker build -t tessara-rv64-tools $(ROOT)/linux
	$(call docker-build,sv2v,--platform linux/amd64)
sram:
	JOBS=$(JOBS) bash $(SYNDIR)/openram/run.sh $(MACROS)
sram-status:
	@python3 $(SYNDIR)/openram/export.py -n || true
lib:
	python3 $(SYNDIR)/openram/export.py

# timing.txt is the last file of the synthesis.  It runs again after a change of the RTL; make -B synth after one of the scripts
synth: $(SYN)/timing.txt
	@printf 'Synthesis complete (ISSUE=%s). Results are ready in %s\n' '$(ISSUE)' '$(patsubst $(ROOT)/%,%,$(SYN))'
$(SYN)/timing.txt: $(RTL_SOURCES)
	OUT=$(SYN) SRAM=$(SRAM) RTL=$(RTL) bash $(SYNDIR)/synth.sh $(PS) $(JOBS)
pnr: $(if $(filter netlist,$(FROM)),$(SYN)/timing.txt)
	SYN=$(SYN) OUT=$(OUT) SRAM=$(SRAM) bash $(SYNDIR)/pnr/pnr.sh $(FROM) $(TO)
compare:
	OUT=$(OUT) SRAM=$(SRAM) bash $(SYNDIR)/pnr/compare.sh
endif
