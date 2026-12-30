# Host entry point. Use the engine's source paths inside the runner so the same
# paths work when the synthesis and P&R scripts mount them in tool containers.
ifeq ($(OS),Windows_NT)
HOST_HOME := $(docker-host-home)
engine = $(call docker-engine-path,$(1))
runner-os := -e TESSARA_WINDOWS=1
else
HOST_HOME := $(HOME)
engine = $(1)
endif

PDK ?= $(HOST_HOME)/opt/nangate
OPENRAM ?= $(HOST_HOME)/opt/OpenRAM
DOCKER_SOCKET ?= /var/run/docker.sock
ifneq ($(OS),Windows_NT)
ifeq ($(shell uname -s),Linux)
socket-group = $(shell stat -c %g "$(DOCKER_SOCKET)" 2>/dev/null)
runner-group = $(if $(socket-group),--group-add $(socket-group))
endif
endif

syn-options := ISSUE BTB SQ SB ROB OOO DC PS JOBS MACROS FORCE FROM TO PERIOD_PS HIGH_PS HIGH THREADS MEM OPTS PULL ROUNDS RUNS WIRE SIZE_TIME ABC IMAGE CXX SV2V DOCKER_USER PROF
syn-inputs := PDK OPENRAM SRAM RTL LIBDIR
syn-outputs := SYN OUT
host-path = $(abspath $(subst \,/,$(1)))
path-env = $(foreach v,$(1),$(if $($(v)),-e "$(v)=$(call engine,$(call host-path,$($(v))))"))
external-paths = $(sort $(filter-out $(ROOT) $(ROOT)/%,$(foreach v,$(1),$(if $($(v)),$(call host-path,$($(v)))))))
external-mounts = $(foreach p,$(call external-paths,$(1)),$(if $(wildcard $(p)/.),$(call docker-mount,$(p),$(call engine,$(p)),$(2))))

.PHONY: help check tools sram sram-status lib synth pnr compare runner
help:
	$(info make -C syn tools          build the runner and prepare the synthesis and P&R tool images)
	$(info make -C syn check          check the Nangate45 platform, SRAM macros and tool images)
	$(info make -C syn synth          synthesize lv_top with ISSUE=1|2|4 and PS=500 by default)
	$(info make -C syn pnr            place and route lv_top with FROM=netlist and TO=drc by default)
	$(info make -C syn compare        compare the layout and synthesis netlists)
	$(info make -C syn sram           build OpenRAM macros. Use sram-status to check them and lib to export them)
	@echo See docs/layout.md for setup and build options.

check tools sram sram-status lib synth pnr compare: runner
	$(if $(filter-out 1,$(words $(ROOT))),$(error The synthesis and P&R project path must not contain spaces: $(ROOT)))
	$(DOCKER) run --rm --init $(docker-user) $(docker-label) $(runner-group) $(runner-os) \
	  $(call docker-mount,$(ROOT),$(call engine,$(ROOT))) $(call docker-mount,$(DOCKER_SOCKET),/var/run/docker.sock) \
	  $(call external-mounts,$(syn-inputs),ro) $(call external-mounts,$(syn-outputs)) \
	  $(call docker-env,$(syn-options)) $(call path-env,$(syn-inputs) $(syn-outputs)) \
	  -w "$(call engine,$(SYNDIR))" $(call docker-image,syn) make --no-print-directory $(docker-flags) SYN_NATIVE=1 $@

runner:
	$(call docker-build,syn)
