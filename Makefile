# Tessara-RV64 core: simulation and test flow.  See README.md.
define HELP
make sim            build the simulator (Verilator, Spike in RV=~/opt/riscv)
make bench          benchmarks
make coremark       CoreMark in lockstep, CM_ITER=100 for more iterations
make embench        Embench-IoT in lockstep, speed against a Cortex-M4;  EMB_VER=1.0, EMB_SETS="o2 o3 clang"
make isa            instruction set tests
make archtest       RISC-V architecture tests, ACT_EXT=PMPSm,Sv for some of them
make directed       directed tests;  make csr, make jtag: CSR and debugger tests
make stress         random programs in lockstep with Spike
make decode         the decoders against Spike, all encodings
make fpu            the FPU against SoftFloat
make lint           Verilator lint of lv_core and lv_top
make ddr5-test      the DDR5 model against the spacing rules;  make ramulator-test: against Ramulator 2
make ddr5-tile      pictures in rows and tiles on the DDR5 model;  make tile DDR5=4800B: on the core
make freertos       FreeRTOS programs;  make zephyr: Zephyr's own tests (compiler in Docker)
make linux-image    kernel and root file system (Docker);  make linux-test: boot, self test, power off;  make linux: shell
make gate-sim       simulator with the synthesized gates beside the RTL
make synth          synthesis, ISSUE=1|2|4, 4 without it (Docker);  make pnr: layout;  make compare: layout against synthesis
make syn-check      does this computer have what synthesis and layout need?   make -C syn: all of their targets
make fpga           bitstream for the XCKU5P board, ISSUE=1|2|4 (Vivado, also on Windows);  make fpga-sim: test it in Vivado's simulator
make fpga-prog      load the bitstream;  make fpga-run PROG=x.elf: load and start a program over the same JTAG cable;  see docs/fpga.md
make clean          remove the simulators
Options of the core: ISSUE= BTB= SQ= SB= ROB= OOO= DC=;  FAST=1 TRACE=1 TOP=1 DDR5=4800B ...: see README.md
endef

ifeq ($(OS),Windows_NT)
# Windows outside WSL2 (PowerShell, cmd): synthesis and layout run in containers (syn/windows.mk); the simulation needs Verilator,
# Spike and the RISC-V compiler of a Linux system, so in WSL2
help:
	$(info $(HELP))
	$(info On Windows outside WSL2 only synth, pnr, compare, syn-check and the fpga targets work here; the rest in WSL2, see README.md)
	@exit 0
synth pnr compare:
	@$(MAKE) --no-print-directory -C syn $@
syn-check:
	@$(MAKE) --no-print-directory -C syn check
LINUX_ONLY := all sim lint fpu clean ddr5-test ramulator-test decode gate-sim stress archtest archtest-build bench bench-build ddr5-tile tile \
              coremark embench embench-build freertos isa isa-build linux-image linux-test linux directed csr jtag zephyr zephyr-build
.PHONY: help synth syn pnr compare syn-check $(LINUX_ONLY)
# syn is also the name of a folder: without a rule make would call it up to date
syn: synth
WINDOWS_NO = $(error make $@ needs Linux or macOS: on Windows run it in WSL2.  Here: make help, synth, pnr, compare, syn-check, fpga, fpga-sim, fpga-prog, fpga-run)
$(LINUX_ONLY):
	$(WINDOWS_NO)
%:
	$(WINDOWS_NO)
else
SHELL     := /bin/bash
ROOT      := $(abspath .)
BUILD     := $(ROOT)/build
VERILATOR ?= verilator
RV        ?= $(HOME)/opt/riscv
THREADS   ?= 1
JOBS      ?= $(shell nproc 2>/dev/null || sysctl -n hw.ncpu)
NATIVE    := $(if $(filter arm64 aarch64,$(shell uname -m)),-mcpu=native,-march=native)
CROSS     ?= $(RV)/bin/riscv64-unknown-elf-

# Core options, each combination is built in its own directory: ISSUE=1, 2 or 4 instructions per cycle, BTB= entries of the
# branch target buffer (0: none), SQ= entries of the store queue, SB= entries of the store buffer behind it, 0: none,
# ROB= entries of the reorder buffer, OOO=0: in-order issue.  Without them the defaults of lv_pkg.sv: 4, 2048 (1024 with
# ISSUE=1 and 2), 16, 8, 128 (64 with ISSUE=2, 32 with ISSUE=1), out of order
# RTLD, SIMD: other folders with the RTL and the testbench; their names become part of the build directory
RTLD      ?= rtl
SIMD      ?= sim
RTL       := $(addprefix $(ROOT)/$(RTLD)/,$(shell cat $(RTLD)/files.f))
LINT_OFF  := -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME -Wno-PINCONNECTEMPTY -Wno-UNDRIVEN
SPIKE_CF  := -std=c++2a -O2 -I$(RV)/include -I$(ROOT)/sim
SPIKE_LF  := -L$(RV)/lib -lriscv -lsoftfloat -Wl,-rpath,$(RV)/lib
VFLAGS    := --cc --exe --build -j $(JOBS) -O3 $(if $(FAST),--no-assert --x-assign fast --x-initial fast --threads $(THREADS),--assert --x-assign unique --x-initial unique) -Wall $(LINT_OFF) --top-module tb_top \
             -CFLAGS "$(SPIKE_CF) $(if $(TRACE),-DTRACE)" -LDFLAGS "$(SPIKE_LF)" -MAKEFLAGS "OPT_FAST='-O3 $(if $(FAST),$(NATIVE))' OPT_SLOW=-O1"
# DC= KiB of data cache, for the programs that have to know it: without DC= the default of lv_pkg.sv, 16 with ISSUE=1 and 2, 32 with 4; a way has 4 KiB
DC_KIB    := $(or $(strip $(DC)),$(if $(filter 1 2,$(ISSUE)),16,32))
DC_W_16   := 4
DC_W_32   := 8
DC_W_64   := 16
DC_W       = $(or $(DC_W_$(strip $(DC))),$(error DC= is the size of the data cache in KiB: 16, 32 or 64))
WDEF      := $(if $(ISSUE),+define+LV_ISSUE=$(ISSUE)) $(if $(BTB),+define+LV_BTB_N=$(BTB)) $(if $(SQ),+define+LV_SQ_N=$(SQ)) $(if $(SB),+define+LV_SB_N=$(SB)) $(if $(ROB),+define+LV_ROB_N=$(ROB)) $(if $(OOO),+define+LV_OOO=$(OOO)) $(if $(DC),+define+LV_DC_WAYS=$(DC_W))
# RAMULATOR=1: the simulator also contains the DDR5 controller of Ramulator 2, for DDR5=4800B,model=ramulator, which sets it by itself
ifneq ($(findstring model=ramulator,$(DDR5)),)
  RAMULATOR := 1
endif
RAM_SRC   ?= $(BUILD)/dl/ramulator2
RAM       := $(BUILD)/ramulator
# DEFS="+define+X=1 ..." TAG=_name: build a variant in its own directory
# TOP=1: simulate lv_top, the core with models of its OpenRAM macros
TB        := $(addprefix $(ROOT)/,$(if $(TOP),$(RTLD)/lv_top.sv $(SIMD)/lvram_model.sv $(SIMD)/tb_lv_top.sv,$(SIMD)/sram_model.sv $(SIMD)/tb_top.sv))
OBJ       := $(BUILD)/$(if $(TRACE),obj_trace,$(if $(FAST),obj_fast,obj))$(if $(TOP),_top)$(if $(ISSUE),_i$(ISSUE))$(if $(BTB),_b$(BTB))$(if $(SQ),_q$(SQ))$(if $(SB),_s$(SB))$(if $(ROB),_r$(ROB))$(if $(OOO),_o$(OOO))$(if $(DC),_d$(DC))$(if $(RAMULATOR),_ram)$(if $(filter-out rtl,$(RTLD)),_$(subst /,-,$(RTLD)))$(if $(filter-out sim,$(SIMD)),_$(subst /,-,$(SIMD)))$(TAG)
# DDR5=4800B: every program runs with a DDR5 memory behind the AXI port instead of a fixed latency; more parameters after commas,
# such as DDR5=5600B,clk=1000,ch=1 (see sim/ddr5.h). The same simulator serves both.
ifdef DDR5
  export LV_DDR5 := $(DDR5)
endif
# FAST=1: no assertions, for long runs such as Linux (THREADS=n helps on an idle machine)
SIM       := $(OBJ)/Vtb_top

.PHONY: all sim lint fpu clean help
all: sim
help:
	$(info $(HELP))
	@:
sim: $(SIM)
$(SIM): $(RTL) $(TB) $(SIMD)/tb.cpp sim/ddr5.h sim/cosim.cpp sim/cosim.h sim/spike_tessara_rv64.h sw/include/tessara_pmu.h $(if $(RAMULATOR),$(RAM)/ddr5.o)
	@mkdir -p $(OBJ)
	@$(VERILATOR) $(VFLAGS) $(WDEF) $(DEFS) $(if $(TRACE),--trace-fst -DLV_DEBUG) -Mdir $(OBJ) $(RTL) $(TB) $(ROOT)/$(SIMD)/tb.cpp $(ROOT)/sim/cosim.cpp $(if $(RAMULATOR),$(RAM)/ddr5.o $(RAM)/lib.o) > $(OBJ)/build.log 2>&1 \
	  || { grep -E 'rror|%Warn' -A6 $(OBJ)/build.log | cut -c1-300 | head -60; exit 1; }

include sw/isa.mk
include sw/tests.mk
include sw/linux.mk
include sw/bench.mk
include sw/coremark.mk
include sw/embench.mk
include sw/freertos.mk
include sw/zephyr.mk
include sw/archtest.mk

lint:
	@python3 sim/check_events.py
	$(VERILATOR) --lint-only -Wall $(LINT_OFF) $(WDEF) $(DEFS) --top-module lv_core $(RTL)
	$(VERILATOR) --lint-only -Wall $(LINT_OFF) $(WDEF) $(DEFS) --top-module lv_top $(RTL) $(ROOT)/$(RTLD)/lv_top.sv $(ROOT)/$(SIMD)/lvram_model.sv

FPU_N ?= 5000000
fpu:
	@mkdir -p $(BUILD)/obj_fpu
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 -Wall $(LINT_OFF) --top-module fpu_tb -Mdir $(BUILD)/obj_fpu \
	  -CFLAGS "-O2 -std=c++17 -I$(RV)/include" -LDFLAGS "-L$(RV)/lib -lsoftfloat -Wl,-rpath,$(RV)/lib" \
	  $(filter %lv_pkg.sv %lv_fp_pkg.sv %lv_fpu_if.sv %lv_prim.sv %lv_fp_fma.sv %lv_fp_misc.sv %lv_fp_divsqrt.sv %lv_fpu.sv,$(RTL)) sim/fpu/fpu_tb.sv sim/fpu/fpu_test.cpp
	$(BUILD)/obj_fpu/Vfpu_tb $(FPU_N)

# the DDR5 model: spacing of all commands under random traffic, latency, bandwidth
ddr5-test:
	@mkdir -p $(BUILD)/ddr
	@c++ -std=c++17 -O2 -Wall -Wextra -o $(BUILD)/ddr/ddr5_test sim/ddr5_test.cpp && $(BUILD)/ddr/ddr5_test
# Ramulator 2 and its connection to the interface of sim/ddr5.h
RAM_CXX   := c++ -std=c++20 -O2 -Wall -Wextra -Wno-unused-parameter -Isim -DLV_RAMULATOR_CFG='"$(RAM)/cfg"' -isystem $(RAM)/fix -isystem $(RAM_SRC)/src
$(RAM)/lib.o: sim/ramulator.sh sim/ramulator_cfg.py
	@mkdir -p $(RAM) && JOBS=$(JOBS) sim/ramulator.sh $(RAM_SRC) $(RAM)
$(RAM)/ddr5.o: sim/ramulator.cpp sim/ddr5.h $(RAM)/lib.o
	@$(RAM_CXX) -c -o $@ sim/ramulator.cpp
# both models: each one's commands checked with the rules of the other side, latency and bandwidth of both
ramulator-test: $(RAM)/ddr5.o
	@$(RAM_CXX) -o $(RAM)/test sim/ramulator_test.cpp $(RAM)/ddr5.o $(RAM)/lib.o && $(RAM)/test $(RAM_ARGS)
.PHONY: ddr5-test ramulator-test

# the decoders against Spike: 9.2 million 32-bit encodings in each of 6 machine states (privilege, FS, frm, TVM, TW, TSR), and
# all compressed ones: is it legal, does it write the same register, and has the expanded instruction the same effect?
DECODE_RUNS := 32_0 32_1 32_2 32_3 32_4 32_5 16
decode:
	@mkdir -p $(BUILD)/obj_decode
	@$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 -Wno-fatal -Wno-lint --top-module decode_tb -Mdir $(BUILD)/obj_decode -CFLAGS "$(SPIKE_CF) -O2 -w" -LDFLAGS "$(SPIKE_LF)" \
	  $(filter %lv_pkg.sv %lv_rvc.sv %lv_decode.sv,$(RTL)) sim/decode/decode_tb.sv sim/decode/decode_test.cpp > $(BUILD)/obj_decode/build.log 2>&1 || { tail -20 $(BUILD)/obj_decode/build.log; exit 1; }
	@$(MAKE) -s -j $(JOBS) $(DECODE_RUNS:%=decode-run-%)
decode-run-%:
	@$(BUILD)/obj_decode/Vdecode_tb $(subst _, ,$*) > $(BUILD)/obj_decode/$*.txt; r=$$?; tail -1 $(BUILD)/obj_decode/$*.txt; exit $$r
.PHONY: decode

# the synthesised lv_top (SYN: directory of the synthesis, GRTL: the RTL it was made from) beside its RTL, which can run in
# lockstep with Spike; the simulation stops when the gates differ in an output or in an access to a memory
include syn/variant.mk
SYN   ?= $(ROOT)/syn/build/synth$(VARIANT)
LIB45 ?= $(HOME)/opt/nangate/lib/NangateOpenCellLibrary_typical.lib
GOBJ  := $(BUILD)/gate$(VARIANT)
GRTL  ?= $(ROOT)/rtl
gate-sim:
	@mkdir -p $(GOBJ)/obj_top $(GOBJ)/inc
	python3 sim/gate/gates.py cells $(LIB45) $(GOBJ)/inc/gate_cells.h
	python3 sim/gate/gates.py wrapper $(SYN)/netlist.json lv_top $(GOBJ)/lv_gates.sv
	python3 sim/gate/gates.py netlist $(LIB45) $(SYN)/netlist.json lv_top $(GOBJ)/top.txt
	@$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --no-assert --x-initial fast -Wno-fatal --top-module tb_top $(WDEF) -Mdir $(GOBJ)/obj_top \
	  -CFLAGS "$(SPIKE_CF) -O3 $(NATIVE) -I$(GOBJ)/inc -I$(ROOT)/sim/gate" -LDFLAGS "$(SPIKE_LF)" $(patsubst $(ROOT)/rtl/%,$(GRTL)/%,$(RTL)) $(GRTL)/lv_top.sv \
	  $(ROOT)/sim/lvram_model.sv $(ROOT)/sim/tb_lv_top.sv $(GOBJ)/lv_gates.sv \
	  $(ROOT)/sim/tb.cpp $(ROOT)/sim/cosim.cpp $(ROOT)/sim/gate/dpi.cpp > $(GOBJ)/build.log 2>&1 || { grep -E 'rror' -A4 $(GOBJ)/build.log | head -40; exit 1; }
	@echo "GATES=$(GOBJ)/top.txt $(GOBJ)/obj_top/Vtb_top"
.PHONY: gate-sim

# synthesis and layout of the core with ISSUE=1, 2 or 4, on macOS, Linux and Windows; more in syn/Makefile and docs/layout.md
synth pnr compare:
	@$(MAKE) --no-print-directory -C syn $@
syn-check:
	@$(MAKE) --no-print-directory -C syn check
.PHONY: synth syn pnr compare syn-check
# syn is also the name of a folder: without a rule make would call it up to date
syn: synth

clean:
	rm -rf $(BUILD)/obj $(BUILD)/obj_fast $(BUILD)/obj_trace $(BUILD)/obj_fpu $(BUILD)/isa

# random programs in lockstep with the reference model
STRESS_N    ?= 60
STRESS_SEED ?= 1
stress: $(SIM)
	@JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_io JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_pte JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_cbo JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_fwd JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
.PHONY: stress
endif

# The FPGA system in fpga/ has its own Makefile, for Linux and Windows
FPGA := fpga-sim fpga-prog fpga-run fpga-run-uart fpga-gui fpga-clean
.PHONY: fpga $(FPGA)
fpga:
	@$(MAKE) --no-print-directory -C fpga bit
$(FPGA):
	@$(MAKE) --no-print-directory -C fpga $(@:fpga-%=%) $(if $(PROG),"PROG=$(abspath $(PROG))")
