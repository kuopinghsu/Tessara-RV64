# FreeRTOS programs in lockstep with Spike.  Kernel: build/dl/freertos, laid out as in the FreeRTOS-Kernel repository
# (11.2.0 used so far).  simple, stress and perf come from the kv32 project, tessara_rv64 tests what is special here.
FR_SRC   ?= $(DL)/freertos
FR_TDIV  ?= 10
FR_PROGS := simple stress perf tessara_rv64
FR_OUT   := $(BUILD)/freertos
FR_PORT  := $(FR_SRC)/portable/GCC/RISC-V
FR_CF    := -march=rv64gc_zba_zbb_zbs_zicond_zicsr_zifencei -mabi=lp64d -mcmodel=medany -O2 -g -fno-common -ffunction-sections -fdata-sections \
            -Isw/freertos -I$(FR_SRC)/include -I$(FR_PORT) $(NEWLIB_FLAGS)
FR_C     := $(addprefix $(FR_SRC)/,tasks.c queue.c list.c timers.c event_groups.c stream_buffer.c portable/MemMang/heap_4.c) $(FR_PORT)/port.c $(FR_PORT)/portASM.S \
            sw/freertos/start.S sw/freertos/platform.c
$(FR_OUT)/%.elf: sw/freertos/samples/%.c $(FR_C) $(wildcard sw/freertos/*.h) sw/freertos/link.ld sw/freertos.mk
	@mkdir -p $(FR_OUT)
	@$(CROSS)gcc $(FR_CF) -Wall -Wno-main -Wno-unused -Wno-format -nostartfiles -static -Tsw/freertos/link.ld -Wl,--gc-sections,--no-warn-rwx-segments $(FR_C) $< -o $@
freertos: $(SIM) $(FR_PROGS:%=$(FR_OUT)/%.elf)
	@MAXC=60000000 python3 sim/run_tests.py $(SIM) $(FR_OUT)/results "--cosim --tdiv $(FR_TDIV)" $(FR_PROGS:%=$(FR_OUT)/%.elf)
.PHONY: freertos
