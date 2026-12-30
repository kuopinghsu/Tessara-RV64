# Zephyr's own tests in lockstep with Spike; board: sw/zephyr/boards/tessara_rv64.  Source: build/dl/zephyr (4.5.1 used so far),
# tools: see sw/zephyr/build.sh.  A test passes when it prints PROJECT EXECUTION SUCCESSFUL.
# core cycles per tick of mtime (10 MHz): some tests keep the core busy for seconds, so few cycles make them bearable
ZE_TDIV  ?= 1
ZE_BUILD ?= 3
export ZE_OUT := $(BUILD)/zephyr
export ZEPHYR_BASE ?= $(DL)/zephyr
ZE_TESTS := $(addprefix arch/riscv/,pmp/clear-pmp-unlocked-entries pmp/isr-stack-guard pmp/mem-attr-entries pmp/null-pointer pmp/pmp-custom-regions \
              userspace/riscv_gp fpu_sharing) \
            $(addprefix kernel/,mem_protect/mem_protect mem_protect/userspace mem_protect/syscalls mem_protect/protection mem_protect/stackprot \
              mem_protect/futex mem_protect/sys_sem mem_protect/obj_validation fpu_sharing/generic threads/thread_apis sched/preempt sched/schedule_api \
              timer/timer_api semaphore/semaphore mutex/mutex_api fatal/exception common)
ze_name   = $(subst /,_,$(1))
# settings of the first suitable entry in the tests.yaml of each test
ZE_OPT_arch_riscv_pmp_mem-attr-entries      := -DDTC_OVERLAY_FILE=memattr_mapping.overlay
ZE_OPT_arch_riscv_pmp_isr-stack-guard       := -DEXTRA_CFLAGS=-DPMP_TEST_FUNC_IDX=0 -DCONFIG_MULTITHREADING=y
ZE_OPT_arch_riscv_userspace_riscv_gp        := -DCONFIG_RISCV_GP=y
ZE_OPT_kernel_mem_protect_mem_protect       := -DCONFIG_TEST_HW_STACK_PROTECTION=n -DCONFIG_MINIMAL_LIBC=y
ZE_OPT_kernel_mem_protect_userspace         := -DCONFIG_TEST_HW_STACK_PROTECTION=n -DCONFIG_COMMON_LIBC_MALLOC_ARENA_SIZE=0
ZE_OPT_kernel_mem_protect_syscalls          := -DCONFIG_TIMESLICING=y -DCONFIG_TIMESLICE_SIZE=20 \
                                               -DEXTRA_CFLAGS=-DCONFIG_WHISPER_TARGET  # 300 ms of stress as in simulators, not 15 s
ZE_OPT_kernel_fpu_sharing_generic           := -DPI_NUM_ITERATIONS=500 -DCONFIG_MAIN_STACK_SIZE=2048
ZE_OPT_kernel_sched_schedule_api            := -DCONFIG_TIMESLICING=y
ZE_ELF   := $(foreach t,$(ZE_TESTS),$(ZE_OUT)/$(call ze_name,$(t)).elf)
ZE_STUB  := 0x83f00000
ZE_ARGS   = --cosim --mem 64 --bin $(ZE_OUT)/boot.bin@$(ZE_STUB) --boot $(ZE_STUB) --tdiv $(ZE_TDIV) --ff 50 --expect SUCCESSFUL
$(ZE_OUT)/boot.bin: sw/zephyr/boot.S
	@mkdir -p $(ZE_OUT)
	@$(CROSS)gcc -march=rv64gc -mabi=lp64d -nostdlib -Ttext=$(ZE_STUB) $< -o $(ZE_OUT)/boot.elf
	@$(CROSS)objcopy -O binary $(ZE_OUT)/boot.elf $@
define ze_rule
$(ZE_OUT)/$(call ze_name,$(1)).elf: sw/zephyr/build.sh $(wildcard sw/zephyr/boards/tessara_rv64/*)
	@JOBS=3 sw/zephyr/build.sh $(call ze_name,$(1)) tests/$(1) $(ZE_OPT_$(call ze_name,$(1)))
endef
$(foreach t,$(ZE_TESTS),$(eval $(call ze_rule,$(t))))
zephyr-build:
	@test -d "$(ZEPHYR_BASE)/tests" || { echo "Zephyr source tree missing at $(ZEPHYR_BASE). Set ZEPHYR_BASE to its checkout directory." >&2; exit 1; }
	@sw/zephyr/build.sh start && { $(MAKE) --no-print-directory -k -j $(ZE_BUILD) $(ZE_ELF); r=$$?; sw/zephyr/build.sh stop; exit $$r; }
# timer_api allows 100 us for a few system calls, 1,000 cycles with ZE_TDIV=1, as if the core had only 10 MHz.  They need more than twice as many, so
# test_timer_remaining passes or fails with the moment at which it starts, at every issue width.  This program gets twice the clock
ZE_FAST  := $(ZE_OUT)/kernel_timer_timer_api.elf
zephyr: $(SIM) $(ZE_OUT)/boot.bin zephyr-build
	@MAXC=400000000 python3 sim/run_tests.py $(SIM) $(ZE_OUT)/results "$(ZE_ARGS)" $(filter-out $(ZE_FAST),$(ZE_ELF))
	@MAXC=800000000 python3 sim/run_tests.py $(SIM) $(ZE_OUT)/results "$(ZE_ARGS) --tdiv $$((2 * $(ZE_TDIV)))" $(filter $(ZE_FAST),$(ZE_ELF))
.PHONY: zephyr zephyr-build
