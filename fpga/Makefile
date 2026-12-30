# Tessara-RV64 on an FPGA.  Runs on Windows (PowerShell, cmd) and Linux and needs only Vivado, which also has the simulator and
# the RISC-V compiler.  More in docs/fpga.md.
define HELP
make sim            simulate the system: boot program, UART, JTAG, a program in DDR4
make bit            synthesis, placement, routing, bitstream; reports in build/<name>
make prog           load the bitstream into the FPGA, over its JTAG port (J4)
make run            load PROG= (ELF, or binary with ADDR=) over the same cable, start it, and show what it prints; without PROG=
                    the self test
make run-uart PORT=COM5   the same over the UART, without the cable
make boot           compile only the boot program and the self test
make gui            open the project of make bit in Vivado
make clean          remove the results of this configuration;  make distclean: all of them
Options: ISSUE=1|2|4 instructions per cycle (2), 4: with smaller queues;  MHZ= clock of the core;  BTB= SQ= SB= ROB= OOO= as in the main Makefile
         DC=16|32|64 KiB of data cache (16);  VIVADO= path of vivado;  JOBS= threads
endef

ISSUE ?= 2
# clock of the core that placement and routing reach, for each issue width
MHZ_1 := 100
MHZ_2 := 100
MHZ_4 := 100
MHZ   ?= $(MHZ_$(ISSUE))
BOARD := xcku5p
JOBS  ?= 8

ifeq ($(filter 1 2 4,$(ISSUE)),)
  $(error ISSUE=$(ISSUE): the core has 1, 2 or 4 issues)
endif
# With its normal sizes the core with 4 issues is larger than the XCKU5P, with these it fits (docs/fpga.md).  The options below come first.
SIZES_4 := LV_ROB_N:64 LV_NPI:96 LV_NSNAP:8 LV_IQ_INT:8 LV_IQ_MEM:12 LV_IQ_FP:8 LV_LQ_N:16 LV_SB_N:4 LV_NSP:0 LV_MSHR_N:4 LV_EV_N:2 LV_PS_DEG:3
# ways of 4 KiB; every width has 16 KiB here without DC=
DC_W_16 := 4
DC_W_32 := 8
DC_W_64 := 16
DC_W    := $(DC_W_$(or $(strip $(DC)),16))
ifeq ($(DC_W),)
  $(error DC=$(DC): the data cache has 16, 32 or 64 KiB)
endif

# the newest Vivado of the usual folders, or the one in the search path
ifeq ($(OS),Windows_NT)
  VIVADO ?= $(or $(lastword $(sort $(wildcard C:/Xilinx/Vivado/*/bin/vivado.bat C:/Xilinx/*/Vivado/bin/vivado.bat C:/AMDDesignTools/*/Vivado/bin/vivado.bat))),vivado.bat)
  PWSH   := powershell -NoProfile -ExecutionPolicy Bypass
  RMDIR  := $(PWSH) -Command Remove-Item -Recurse -Force -ErrorAction Ignore
else
  VIVADO ?= $(or $(lastword $(sort $(wildcard /opt/Xilinx/Vivado/*/bin/vivado /tools/Xilinx/Vivado/*/bin/vivado))),vivado)
  PWSH   := pwsh -NoProfile
  RMDIR  := rm -rf
endif

include ../syn/common/scripts/variant.mk
NAME  := $(BOARD)_i$(ISSUE)$(patsubst _i$(ISSUE)%,%,$(VARIANT))
OUT   := build/$(NAME)
PROG  ?= $(OUT)/selftest.elf
ADDR  ?= 0x80000000
A1    ?= 0
export PROG ADDR A1
# with a colon: vivado.bat on Windows would break an argument at an equals sign
DEFS  := LV_ISSUE:$(ISSUE) $(if $(BTB),LV_BTB_N:$(BTB)) $(if $(SQ),LV_SQ_N:$(SQ)) $(if $(SB),LV_SB_N:$(SB)) $(if $(ROB),LV_ROB_N:$(ROB)) $(if $(OOO),LV_OOO:$(OOO)) LV_DC_WAYS:$(DC_W)
DEFS  += $(foreach s,$(SIZES_$(ISSUE)),$(if $(filter $(firstword $(subst :, ,$s)):%,$(DEFS)),,$s))
TCL    = $(VIVADO) -mode batch -notrace -nojournal -log build/$(NAME)_$1.log -source flow.tcl -tclargs $1 $(BOARD) $(OUT) $(MHZ) $(JOBS) $(DEFS)

.PHONY: help sim bit prog run run-uart boot gui clean distclean
help:
	$(info $(HELP))
	@exit 0
sim bit prog run boot clean: | build
	@$(call TCL,$@)
gui:
	$(VIVADO) -mode gui -nojournal -nolog $(OUT)/vivado/$(NAME).xpr
run-uart:
	@$(if $(PORT),,$(error PORT= is missing, for example PORT=COM5))$(PWSH) -File load.ps1 -Port $(PORT) -Program $(PROG) -Addr $(ADDR) -A1 $(A1)
distclean:
	$(RMDIR) build
build:
	mkdir build
