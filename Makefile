# Tessara-RV64 core: simulation and test flow.  See README.md.
define HELP
make sim            build the simulator (Verilator and Spike, in Docker on Windows)
make sim-run        run the simulator with SIM_ARGS="..." (Windows defaults to a smoke test in Docker)
make bench          build and run the benchmarks (uses Docker on Windows)
make coremark       CoreMark in lockstep, CM_ITER=100 for more iterations
                    KANATA=1 writes a Kanata pipeline trace per CoreMark build
make coremark-pro   CoreMark-PRO in lockstep, nine workloads, also with FP;  CMP_W="sha-test zip-test" for some of them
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
make ppa            routed power, performance and area, PLATFORM=nangate45|asap7 CORNER=TC|WC ISSUE=1|2|4
make syn-check      does this computer have what synthesis and layout need?   make -C syn: all of their targets
make user-guide-pdf build the datasheet and English product brief in docs (Docker)
make fpga           bitstream for the XCKU5P board, ISSUE=1|2|4 (Vivado, also on Windows);  make fpga-sim: test it in Vivado's simulator
make fpga-prog      load the bitstream;  make fpga-run PROG=x.elf: load and start a program over the same JTAG cable;  see docs/fpga.md
make clean          remove the simulators
Options of the core: ISSUE= BTB= SQ= SB= ROB= OOO= DC=;  FAST=1 TRACE=1 WAVE=1 TOP=1 DDR5=4800B ...: see README.md
endef

ifeq ($(OS),Windows_NT)
# Build and run the simulator in a Linux container from native Windows shells.
ROOT := $(CURDIR)
help:
	$(info $(HELP))
	$(info Windows Docker targets: $(WINDOWS_SIM_TARGETS))
	$(info Synthesis, layout and PDFs also use Docker. FPGA targets use native Vivado. See README.md for workload prerequisites.)
	@exit 0
.PHONY: help
else
SHELL     := /bin/bash
ROOT      := $(abspath .)
BUILD     := $(ROOT)/build
DL        ?= $(BUILD)/dl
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
ifeq ($(WAVE),1)
override TRACE := 1
export LV_WAVE := 1
endif
KANATA_TB := $(if $(filter 1,$(KANATA)),$(ROOT)/sim/kanata.sv)
VFLAGS    := --cc --exe --build -j $(JOBS) -O3 $(if $(FAST),--no-assert --x-assign fast --x-initial fast --threads $(THREADS),--assert --x-assign unique --x-initial unique) -Wall $(LINT_OFF) --top-module tb_top \
             -CFLAGS "$(SPIKE_CF) $(if $(TRACE),-DTRACE) $(if $(KANATA_TB),-DKANATA)" -LDFLAGS "$(SPIKE_LF)" -MAKEFLAGS "OPT_FAST='-O3 $(if $(FAST),$(NATIVE))' OPT_SLOW=-O1"
# DC= KiB of data cache, for the programs that have to know it: without DC= the default of lv_pkg.sv, 16 with ISSUE=1 and 2, 32 with 4; a way has 4 KiB
DC_KIB    := $(or $(strip $(DC)),$(if $(filter 1 2,$(ISSUE)),16,32))
DC_W_16   := 4
DC_W_32   := 8
DC_W_64   := 16
DC_W       = $(or $(DC_W_$(strip $(DC))),$(error DC= is the size of the data cache in KiB: 16, 32 or 64))
WDEF      := $(if $(ISSUE),+define+LV_ISSUE=$(ISSUE)) $(if $(BTB),+define+LV_BTB_N=$(BTB)) $(if $(SQ),+define+LV_SQ_N=$(SQ)) $(if $(SB),+define+LV_SB_N=$(SB)) $(if $(ROB),+define+LV_ROB_N=$(ROB)) $(if $(OOO),+define+LV_OOO=$(OOO)) $(if $(DC),+define+LV_DC_WAYS=$(DC_W))
# RAMULATOR=1: the simulator also contains the DDR5 controller of Ramulator 2. DDR5= uses that controller unless model=own is set.
ifneq ($(strip $(DDR5)),)
  ifeq ($(findstring model=own,$(DDR5)),)
    RAMULATOR := 1
  endif
endif
ifneq ($(findstring model=ramulator,$(DDR5)),)
  RAMULATOR := 1
endif
RAM_SRC   ?= $(DL)/ramulator2
RAM       := $(BUILD)/ramulator
# DEFS="+define+X=1 ..." TAG=_name: build a variant in its own directory
# TOP=1: simulate lv_top, the core with models of its OpenRAM macros
TB        := $(addprefix $(ROOT)/,$(if $(TOP),$(RTLD)/lv_top.sv $(SIMD)/lvram_model.sv $(SIMD)/tb_lv_top.sv,$(SIMD)/sram_model.sv $(SIMD)/tb_top.sv))
OBJ       := $(BUILD)/$(if $(TRACE),obj_trace,$(if $(FAST),obj_fast,obj))$(if $(KANATA_TB),_kanata)$(if $(TOP),_top)$(if $(ISSUE),_i$(ISSUE))$(if $(BTB),_b$(BTB))$(if $(SQ),_q$(SQ))$(if $(SB),_s$(SB))$(if $(ROB),_r$(ROB))$(if $(OOO),_o$(OOO))$(if $(DC),_d$(DC))$(if $(RAMULATOR),_ram)$(if $(filter-out rtl,$(RTLD)),_$(subst /,-,$(RTLD)))$(if $(filter-out sim,$(SIMD)),_$(subst /,-,$(SIMD)))$(TAG)
# DDR5=4800B: every program runs with a DDR5 memory behind the AXI port instead of a fixed latency; more parameters after commas,
# such as DDR5=5600B,clk=1000,ch=1 (see sim/ddr5.h). The default controller is Ramulator 2. model=own selects the controller of ddr5.h.
ifdef DDR5
  export LV_DDR5 := $(DDR5)
endif
# FAST=1: no assertions, for long runs such as Linux (THREADS=n helps on an idle machine)
SIM       := $(OBJ)/Vtb_top

.PHONY: all sim sim-run sim-smoke lint fpu clean help
all: sim
help:
	$(info $(HELP))
	@:
sim: $(SIM)
SIM_ARGS ?= --help
sim-run: $(SIM)
	@$(SIM) $(SIM_ARGS)
sim-smoke: $(SIM) $(BUILD)/tests/fence_csr.elf
	@echo "Running the fence/CSR smoke test in lockstep with Spike"
	@$(SIM) --cosim --stats --max 1000000 $(BUILD)/tests/fence_csr.elf
$(SIM): $(RTL) $(TB) $(KANATA_TB) $(SIMD)/tb.cpp sim/ddr5.h sim/cosim.cpp sim/cosim.h sim/spike_tessara_rv64.h sw/include/tessara_pmu.h $(if $(RAMULATOR),$(RAM)/ddr5.o)
	@mkdir -p $(OBJ)
	@echo "Building simulator $(SIM) (log in $(OBJ)/build.log)"
	@$(VERILATOR) $(VFLAGS) $(WDEF) $(DEFS) $(if $(TRACE),--trace-fst -DLV_DEBUG) -Mdir $(OBJ) $(RTL) $(TB) $(KANATA_TB) $(ROOT)/$(SIMD)/tb.cpp $(ROOT)/sim/cosim.cpp $(if $(RAMULATOR),$(RAM)/ddr5.o $(RAM)/lib.o) > $(OBJ)/build.log 2>&1 \
	  || { grep -E 'rror|%Warn' -A6 $(OBJ)/build.log | cut -c1-300 | head -60; exit 1; }

include sw/isa.mk
include sw/tests.mk
include sw/linux.mk
include sw/bench.mk
include sw/coremark.mk
include sw/embench.mk
include sw/coremark-pro.mk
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
include syn/common/scripts/variant.mk
SYN   ?= $(ROOT)/syn/build/synth$(VARIANT)
LIB45 ?= $(HOME)/opt/nangate/lib/NangateOpenCellLibrary_typical.lib
GOBJ  := $(BUILD)/gate$(VARIANT)
GRTL  ?= $(ROOT)/rtl
gate-sim: $(LIB45) $(SYN)/netlist.json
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

clean:
	rm -rf $(BUILD)/obj $(BUILD)/obj_fast $(BUILD)/obj_trace $(BUILD)/obj{,_fast,_trace}_kanata $(BUILD)/obj_fpu $(BUILD)/isa

# random programs in lockstep with the reference model
STRESS_N    ?= 60
STRESS_SEED ?= 1
stress: $(SIM)
	@JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_io JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_pte JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_cbo JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_fwd JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
	@GEN=gen_fp JOBS=$(JOBS) python3 sw/stress/stress.py $(SIM) $(CROSS)gcc $(STRESS_SEED) $(STRESS_N)
.PHONY: stress
endif

include docker/common.mk

ifeq ($(OS),Windows_NT)
include docker/windows.mk
endif

.PHONY: synth syn ppa pnr compare syn-check user-guide-pdf
syn: synth
synth ppa pnr compare:
	@$(MAKE) --no-print-directory -C syn $@
syn-check:
	@$(MAKE) --no-print-directory -C syn check
user-guide-pdf:
	$(call docker-build,pdf)
	$(DOCKER) run --rm --network none $(docker-user) $(docker-label) $(docker-project) $(call docker-image,pdf) \
	  ruby /work/docker/render-pdfs.rb /work/docs datasheet.adoc Tessara-RV64_Product_Brief_EN.adoc

# The FPGA system in fpga/ has its own Makefile, for Linux and Windows
FPGA := fpga-sim fpga-prog fpga-run fpga-run-uart fpga-gui fpga-clean
.PHONY: fpga $(FPGA)
fpga:
	@$(MAKE) --no-print-directory -C fpga bit
$(FPGA):
	@$(MAKE) --no-print-directory -C fpga $(@:fpga-%=%) $(if $(PROG),"PROG=$(abspath $(PROG))")
