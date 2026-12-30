# Run the normal project recipes inside Linux containers. Keep /work stable so
# Verilator can reuse the generated simulator across different Make targets.
WINDOWS_SIM_TARGETS := all sim sim-run sim-smoke bench bench-build coremark embench embench-build \
    lint fpu decode directed csr jtag stress isa isa-build archtest archtest-build freertos \
    ddr5-test ramulator-test ddr5-tile tile linux-image linux-test linux zephyr zephyr-build gate-sim clean
WINDOWS_NESTED_DOCKER := linux-image zephyr zephyr-build
WINDOWS_ZEPHYR := zephyr zephyr-build
WINDOWS_NEWLIB := $(if $(CROSS),,embench embench-build freertos)
JOBS ?= 4
DL ?= /work/build/dl
LX ?= /work/build/linux
LOCAL_TESTS := build/dl/riscv-tests/src
TESTS ?= $(if $(and $(wildcard $(LOCAL_TESTS)/benchmarks/common/test.ld),$(wildcard $(LOCAL_TESTS)/env/encoding.h)),/work/$(LOCAL_TESTS),/opt/riscv-tests)
PDK ?= $(docker-host-home)/opt/nangate

SIM_OPTIONS := ISSUE BTB SQ SB ROB OOO DC FAST THREADS TRACE TOP RTLD SIMD TAG DEFS DDR5 RAMULATOR RAM_SRC \
    SIM_ARGS BENCH_ARGS FPU_N RAM_ARGS ISA_ARGS STRESS_N STRESS_SEED CSR_SEED PMP_SEEDS JTAG_SEEDS \
    CM_SRC CM_ITER CM_ARGS CLANG EMB_SRC EMB_VER EMB_SETS EMB_ARGS ACT ACT_EXT ACT_NA ACT_ARGS \
    FR_SRC FR_TDIV BOOTARGS COSIM LINUX_ARGS ZEPHYR_BASE ZVENV ZCROSS ZE_BUILD ZE_TDIV SYN GRTL LIB45 CROSS

windows-target = $(if $(and $(filter sim-run,$@),$(if $(strip $(SIM_ARGS)),,yes)),sim-smoke,$@)
windows-terminal = $(if $(filter linux,$@),--interactive --tty,$(if $(and $(filter sim-run,$@),$(filter --stdin,$(SIM_ARGS))),--interactive))
windows-socket = $(if $(filter $(WINDOWS_NESTED_DOCKER),$@),$(call docker-mount,/var/run/docker.sock,/var/run/docker.sock) -e "TESSARA_HOST_ROOT=$(call docker-engine-path,$(ROOT))")
windows-pdk = $(if $(filter gate-sim,$@),$(if $(filter undefined,$(origin LIB45)),$(call docker-mount,$(subst \,/,$(PDK)),/pdk,ro) -e LIB45=/pdk/lib/NangateOpenCellLibrary_typical.lib))
windows-image = sim

# Different host goals may share a simulator or test output directory. Each
# container still uses JOBS for its own parallel build and simulation work.
.NOTPARALLEL:
.PHONY: $(WINDOWS_SIM_TARGETS) sim-image sim-coremark-image sim-zephyr-image sim-newlib-image zephyr-tools
$(filter-out coremark $(WINDOWS_ZEPHYR) $(WINDOWS_NEWLIB),$(WINDOWS_SIM_TARGETS)): sim-image
coremark: sim-coremark-image
coremark: private windows-image = sim-coremark
$(WINDOWS_ZEPHYR): sim-zephyr-image zephyr-tools
$(WINDOWS_ZEPHYR): private windows-image = sim-zephyr
ifneq ($(WINDOWS_NEWLIB),)
$(WINDOWS_NEWLIB): sim-newlib-image
$(WINDOWS_NEWLIB): private windows-image = sim-newlib
endif
$(WINDOWS_SIM_TARGETS):
	$(DOCKER) run --rm --init $(windows-terminal) $(docker-project) $(windows-socket) $(windows-pdk) \
	  $(call docker-env,$(SIM_OPTIONS)) -e "OPENSBI=$(or $(OPENSBI),$(DL)/opensbi/fw_dynamic.bin)" \
	  $(call docker-image,$(windows-image)) make --no-print-directory $(docker-flags) \
	  BUILD=/work/build/docker-sim "DL=$(DL)" "LX=$(LX)" JOBS=$(JOBS) "TESTS=$(TESTS)" $(windows-target)

sim-image sim-coremark-image sim-zephyr-image sim-newlib-image:
	$(call docker-build,$(@:-image=))
zephyr-tools:
	$(DOCKER) build -t tessara-rv64-tools linux
