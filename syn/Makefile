# Memories, synthesis and layout.  make -C syn <target>; every target runs a script that says more in its first lines.
SYNDIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
ROOT   := $(abspath $(SYNDIR)/..)
BUILD  := $(SYNDIR)/build
SCRIPTS := $(SYNDIR)/common/scripts
PLATFORM ?= nangate45
CORNER ?= TC
ifeq ($(filter $(CORNER),TC WC),)
$(error CORNER=$(CORNER) must be TC or WC)
endif
ifeq ($(PLATFORM),nangate45)
MEMORY ?= openram
else ifeq ($(PLATFORM),asap7)
MEMORY ?= fakeram
else
$(error PLATFORM=$(PLATFORM) has no configured ASIC flow)
endif
ifeq ($(filter $(PLATFORM)/$(MEMORY),nangate45/openram asap7/fakeram),)
$(error Unsupported PLATFORM=$(PLATFORM) MEMORY=$(MEMORY) combination)
endif
export PLATFORM MEMORY CORNER
include $(ROOT)/docker/common.mk
.DEFAULT_GOAL := help

ifneq ($(SYN_NATIVE),1)
include $(SCRIPTS)/docker.mk
else
RTL    ?= $(ROOT)/rtl
RTL_SOURCES := $(addprefix $(RTL)/,$(shell cat $(RTL)/files.f) lv_top.sv)

# The core: ISSUE=1, 2 or 4 instructions per cycle, 4 without it, and the options BTB= SQ= SB= ROB= OOO= DC= as in the main Makefile (docs/benchmarks.md).
# Every core has its own results: build/synth_i4 and build/pnr_i4 for the default one, build/synth_i1, build/pnr_i2_r32 ... for the others
ISSUE  ?= 4
ifeq ($(filter 1 2 4,$(ISSUE)),)
  $(error ISSUE=$(ISSUE): the core has 1, 2 or 4 issues)
endif
include $(SCRIPTS)/variant.mk
export ISSUE BTB SQ SB ROB OOO DC

PS     ?= 500
JOBS   ?= 4
MACROS ?=
FROM   ?= netlist
TO     ?= $(if $(filter asap7,$(PLATFORM)),finish,drc)
SYN    ?= $(if $(filter asap7,$(PLATFORM)),$(BUILD)/asap7/synth$(VARIANT)_$(PS)ps,$(BUILD)/synth$(VARIANT))
OUT    ?= $(if $(filter asap7,$(PLATFORM)),$(BUILD)/asap7/pnr$(VARIANT),$(BUILD)/pnr$(VARIANT))
# the models of the memory macros: synthesis works without them, with assumed timing; the layout needs them
SRAM   ?= $(SYNDIR)/memory/openram/lib
IMAGE  ?= ghcr.io/librelane/librelane:3.0.4
NANGATE := $(SYNDIR)/platforms/nangate45/pnr
OPENRAM_SCRIPTS := $(SYNDIR)/memory/openram
SYN_SCRIPTS := $(wildcard $(SCRIPTS)/*.py $(SCRIPTS)/*.sh $(SCRIPTS)/*.cpp)
ifeq ($(PLATFORM),asap7)
SYN_SCRIPTS += $(wildcard $(SYNDIR)/platforms/asap7/*.py $(SYNDIR)/platforms/asap7/*.tcl $(SYNDIR)/platforms/asap7/*.v $(SYNDIR)/common/constraints/*.sdc $(SYNDIR)/memory/fakeram/*.py)
SYN_SCRIPTS += $(OPENRAM_SCRIPTS)/macros.py
PDK ?= $(HOME)/opt/asap7
export PDK
SYN_LIBS := $(wildcard $(PDK)/lib/NLDM/*_RVT_TT_nldm_*.lib* $(PDK)/lib/NLDM/fakeram*.lib $(PDK)/lib/NLDM/fakeregfile_128x64.lib)
else
SYN_LIBS := $(wildcard $(SRAM)/lvram.lib $(SRAM)/lvram.v)
endif
ROUTED ?= $(OUT)
PPA_OUT ?= $(BUILD)/ppa/$(PLATFORM)/$(notdir $(ROUTED))_$(CORNER)

.PHONY: help check tools sram sram-status lib synth ppa pnr compare
help:
	@echo 'make -C syn check         is everything here that this computer needs?  (macOS, Linux, Windows)'
	@echo 'make -C syn tools         gets the Docker images'
	@echo 'make -C syn synth         synthesis of lv_top, core and memories        ISSUE=1|2|4, PS=$(PS) (clock period in ps), JOBS=$(JOBS)'
	@echo 'make -C syn synth PLATFORM=asap7 PDK=...   ASAP7 synthesis timing with FakeRAM'
	@echo 'make -C syn ppa           routed PPA, PLATFORM=nangate45|asap7, CORNER=TC|WC, ISSUE=1|2|4'
	@echo 'make -C syn pnr           layout of lv_top, PLATFORM=nangate45|asap7, ISSUE=1|2|4, FROM=$(FROM) TO=$(TO)'
	@echo 'make -C syn compare       netlist of the layout against the synthesis   ISSUE=1|2|4'
	@echo 'make -C syn sram          OpenRAM macros and their circuit simulation   MACROS="lvram_bht ..." (all), JOBS=$(JOBS), FORCE=1'
	@echo 'make -C syn sram-status   which macros are finished'
	@echo 'make -C syn lib           finished OpenRAM macros -> memory/openram/lib'
	@echo 'Synthesis results ($(PLATFORM)/$(MEMORY), ISSUE=$(ISSUE)): $(SYN)'

check:
	@bash $(SCRIPTS)/check.sh
tools:
	docker image inspect $(IMAGE) > /dev/null 2>&1 || docker pull $(IMAGE)
	docker build -t tessara-rv64-tools $(ROOT)/linux
	$(call docker-build,sv2v,--platform linux/amd64)
ifeq ($(PLATFORM),nangate45)
sram:
	JOBS=$(JOBS) bash $(OPENRAM_SCRIPTS)/run.sh $(MACROS)
sram-status:
	@python3 $(OPENRAM_SCRIPTS)/export.py -n || true
lib:
	python3 $(OPENRAM_SCRIPTS)/export.py
pnr: $(if $(filter netlist,$(FROM)),$(SYN)/timing.txt)
	SYN=$(SYN) OUT=$(OUT) SRAM=$(SRAM) bash $(NANGATE)/pnr.sh $(FROM) $(TO)
compare:
	OUT=$(OUT) SRAM=$(SRAM) bash $(NANGATE)/compare.sh
else
pnr: $(if $(filter netlist,$(FROM)),$(SYN)/elab.il)
	SYN=$(SYN) OUT=$(OUT) bash $(SYNDIR)/platforms/asap7/pnr.sh $(FROM) $(TO) $(PS) $(JOBS)
$(SYN)/elab.il: $(RTL_SOURCES) $(RTL)/files.f $(OPENRAM_SCRIPTS)/macros.py
	OUT=$(SYN) SRAM=$(SRAM) RTL=$(RTL) bash $(SCRIPTS)/synth.sh $(PS) $(JOBS)
sram sram-status lib compare:
	@echo '$@ is available for PLATFORM=nangate45.' >&2; exit 1
endif

# timing.txt is written only after synthesis and timing analysis complete.
synth: $(SYN)/timing.txt
	@printf 'Synthesis complete (ISSUE=%s). Results are ready in %s\n' '$(ISSUE)' '$(patsubst $(ROOT)/%,%,$(SYN))'
$(SYN)/timing.txt: $(RTL_SOURCES) $(RTL)/files.f $(SYN_SCRIPTS) $(SYN_LIBS)
	OUT=$(SYN) SRAM=$(SRAM) RTL=$(RTL) bash $(SCRIPTS)/synth.sh $(PS) $(JOBS)

ppa:
ifeq ($(origin ROUTED),file)
	+@if [ ! -s '$(ROUTED)/route.odb' ] || [ '$(ROUTED)/netlist.v' -nt '$(ROUTED)/route.odb' ]; then \
	  $(MAKE) pnr FROM=netlist TO=finish OUT='$(ROUTED)'; \
	elif [ ! -s '$(ROUTED)/chip.spef' ] || [ ! -s '$(ROUTED)/chip.sdc' ] || \
	     [ '$(ROUTED)/route.odb' -nt '$(ROUTED)/chip.spef' ] || [ '$(ROUTED)/route.odb' -nt '$(ROUTED)/chip.sdc' ]; then \
	  $(MAKE) pnr FROM=finish TO=finish OUT='$(ROUTED)'; fi
endif
	ROUTED=$(ROUTED) SRAM=$(SRAM) PPA_OUT=$(PPA_OUT) bash $(SCRIPTS)/ppa.sh
endif
