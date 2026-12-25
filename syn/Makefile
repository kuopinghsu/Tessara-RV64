# Memories, synthesis and layout.  make -C syn <target>; every target runs a script that says more in its first lines.
SYNDIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
ROOT   := $(abspath $(SYNDIR)/..)
BUILD  := $(SYNDIR)/build
RTL    := $(addprefix $(ROOT)/rtl/,$(shell cat $(ROOT)/rtl/files.f) lv_top.sv)

PS     ?= 500
JOBS   ?= 4
MACROS ?=
FROM   ?= netlist
TO     ?= drc
SYN    ?= $(BUILD)/synth
OUT    ?= $(BUILD)/pnr
# the models of the memory macros: synthesis works without them, with assumed timing; the layout needs them
SRAM   ?= $(SYNDIR)/lib

.PHONY: help sram sram-status lib synth pnr compare
help:
	@echo 'make -C syn sram          OpenRAM macros and their circuit simulation   MACROS="lvram_bht ..." (all), JOBS=$(JOBS), FORCE=1'
	@echo 'make -C syn sram-status   which macros are finished'
	@echo 'make -C syn lib           finished macros -> syn/lib'
	@echo 'make -C syn synth         synthesis of lv_top, core and memories        PS=$(PS) (clock period in ps), JOBS=$(JOBS)'
	@echo 'make -C syn pnr           layout of lv_top, needs the macros in syn/lib FROM=$(FROM) TO=$(TO), PERIOD_PS=1667'
	@echo 'make -C syn compare       netlist of the layout against the synthesis'

sram:
	JOBS=$(JOBS) $(SYNDIR)/openram/run.sh $(MACROS)
sram-status:
	@$(SYNDIR)/openram/export.py -n || true
lib:
	$(SYNDIR)/openram/export.py

# timing.txt is the last file of the synthesis.  It runs again after a change of the RTL; make -B synth after one of the scripts
synth: $(SYN)/timing.txt
$(SYN)/timing.txt: $(RTL)
	OUT=$(SYN) SRAM=$(SRAM) $(SYNDIR)/synth.sh $(PS) $(JOBS)
pnr: $(if $(filter netlist,$(FROM)),$(SYN)/timing.txt)
	SYN=$(SYN) OUT=$(OUT) SRAM=$(SRAM) $(SYNDIR)/pnr/pnr.sh $(FROM) $(TO)
compare:
	OUT=$(OUT) SRAM=$(SRAM) $(SYNDIR)/pnr/compare.sh
