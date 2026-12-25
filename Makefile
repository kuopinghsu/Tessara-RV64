# LV core: simulation and test flow.  See README.md.
SHELL     := /bin/bash
ROOT      := $(abspath .)
BUILD     := $(ROOT)/build
VERILATOR ?= verilator
RV        ?= $(HOME)/opt/riscv
THREADS   ?= 1
JOBS      ?= $(shell sysctl -n hw.ncpu 2>/dev/null || nproc)
CROSS     ?= $(RV)/bin/riscv64-unknown-elf-

RTL       := $(addprefix $(ROOT)/rtl/,$(shell cat rtl/files.f))
LINT_OFF  := -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME -Wno-PINCONNECTEMPTY -Wno-UNDRIVEN
SPIKE_CF  := -std=c++2a -O2 -I$(RV)/include -I$(ROOT)/sim
SPIKE_LF  := -L$(RV)/lib -lriscv -lsoftfloat -Wl,-rpath,$(RV)/lib
VFLAGS    := --cc --exe --build -j $(JOBS) -O3 $(if $(FAST),--no-assert --x-assign fast --x-initial fast --threads $(THREADS),--assert --x-assign unique --x-initial unique) -Wall $(LINT_OFF) --top-module tb_top \
             -CFLAGS "$(SPIKE_CF) $(if $(TRACE),-DTRACE)" -LDFLAGS "$(SPIKE_LF)" -MAKEFLAGS "OPT_FAST='-O3 $(if $(FAST),-mcpu=native)' OPT_SLOW=-O1"
# DEFS="+define+X=1 ..." TAG=_name: build a variant in its own directory
# TOP=1: simulate lv_top, the core with models of its OpenRAM macros
TB        := $(addprefix $(ROOT)/,$(if $(TOP),rtl/lv_top.sv sim/lvram_model.sv sim/tb_lv_top.sv,sim/sram_model.sv sim/tb_top.sv))
OBJ       := $(BUILD)/$(if $(TRACE),obj_trace,$(if $(FAST),obj_fast,obj))$(if $(TOP),_top)$(TAG)
# FAST=1: no assertions, for long runs such as Linux (THREADS=n helps on an idle machine)
SIM       := $(OBJ)/Vtb_top

.PHONY: all sim lint fpu clean
all: sim
sim: $(SIM)
$(SIM): $(RTL) $(TB) sim/tb.cpp sim/cosim.cpp sim/cosim.h
	@mkdir -p $(OBJ)
	@$(VERILATOR) $(VFLAGS) $(DEFS) $(if $(TRACE),--trace-fst -DLV_DEBUG) -Mdir $(OBJ) $(RTL) $(TB) $(ROOT)/sim/tb.cpp $(ROOT)/sim/cosim.cpp > $(OBJ)/build.log 2>&1 \
	  || { grep -E 'rror|%Warn' -A6 $(OBJ)/build.log | cut -c1-300 | head -60; exit 1; }

include sw/isa.mk
include sw/tests.mk
include sw/linux.mk
include sw/bench.mk
include sw/coremark.mk

lint:
	$(VERILATOR) --lint-only -Wall $(LINT_OFF) --top-module lv_core $(RTL)
	$(VERILATOR) --lint-only -Wall $(LINT_OFF) --top-module lv_top $(RTL) $(ROOT)/rtl/lv_top.sv $(ROOT)/sim/lvram_model.sv

FPU_N ?= 5000000
fpu:
	@mkdir -p $(BUILD)/obj_fpu
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 -Wall $(LINT_OFF) --top-module fpu_tb -Mdir $(BUILD)/obj_fpu \
	  -CFLAGS "-O2 -std=c++17 -I$(RV)/include" -LDFLAGS "-L$(RV)/lib -lsoftfloat -Wl,-rpath,$(RV)/lib" \
	  $(filter %lv_pkg.sv %lv_fp_pkg.sv %lv_fpu_if.sv %lv_prim.sv %lv_fp_fma.sv %lv_fp_misc.sv %lv_fp_divsqrt.sv %lv_fpu.sv,$(RTL)) sim/fpu/fpu_tb.sv sim/fpu/fpu_test.cpp
	$(BUILD)/obj_fpu/Vfpu_tb $(FPU_N)

# the synthesised lv_top (SYN: directory of the synthesis, GRTL: the RTL it was made from) beside its RTL, which can run in
# lockstep with Spike; the simulation stops when the gates differ in an output or in an access to a memory
SYN   ?= $(ROOT)/syn/build/synth
LIB45 ?= $(HOME)/opt/nangate/lib/NangateOpenCellLibrary_typical.lib
GOBJ  := $(BUILD)/gate
GRTL  ?= $(ROOT)/rtl
gate-sim:
	@mkdir -p $(GOBJ)/obj_top $(GOBJ)/inc
	python3 sim/gate/gates.py cells $(LIB45) $(GOBJ)/inc/gate_cells.h
	python3 sim/gate/gates.py wrapper $(SYN)/netlist.json lv_top $(GOBJ)/lv_gates.sv
	python3 sim/gate/gates.py netlist $(LIB45) $(SYN)/netlist.json lv_top $(GOBJ)/top.txt
	@$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --no-assert --x-initial fast -Wno-fatal --top-module tb_top -Mdir $(GOBJ)/obj_top \
	  -CFLAGS "$(SPIKE_CF) -O3 -mcpu=native -I$(GOBJ)/inc -I$(ROOT)/sim/gate" -LDFLAGS "$(SPIKE_LF)" $(patsubst $(ROOT)/rtl/%,$(GRTL)/%,$(RTL)) $(GRTL)/lv_top.sv \
	  $(ROOT)/sim/lvram_model.sv $(ROOT)/sim/tb_lv_top.sv $(GOBJ)/lv_gates.sv \
	  $(ROOT)/sim/tb.cpp $(ROOT)/sim/cosim.cpp $(ROOT)/sim/gate/dpi.cpp > $(GOBJ)/build.log 2>&1 || { grep -E 'rror' -A4 $(GOBJ)/build.log | head -40; exit 1; }
	@echo "GATES=$(GOBJ)/top.txt $(GOBJ)/obj_top/Vtb_top"
.PHONY: gate-sim

clean:
	rm -rf $(BUILD)/obj $(BUILD)/obj_fast $(BUILD)/obj_trace $(BUILD)/obj_fpu $(BUILD)/isa

# random programs in lockstep with the reference model
STRESS_N    ?= 60
STRESS_SEED ?= 1
stress: $(SIM)
	@JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
.PHONY: stress
