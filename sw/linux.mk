# Linux boot image: OpenSBI fw_dynamic + kernel Image (initramfs inside) + device tree
LX       ?= $(BUILD)/linux
OPENSBI  ?= $(HOME)/riscv-gnu-toolchain/qemu/pc-bios/opensbi-riscv64-generic-fw_dynamic.bin
DTC      ?= dtc
BOOTARGS ?= earlycon=sbi console=ttyS0
STUB     := 0x87e00000
LX_ARGS   = --mem 128 --bin $(OPENSBI)@0x80000000 --bin $(LX)/Image@0x80200000 --bin $(1)@$(STUB) --boot $(STUB)
LX_INPUTS := $(DL)/linux/linux-6.12.123.tar.xz $(DL)/busybox/busybox-1.36.1.tar.bz2
# A client running inside Docker must pass source paths as seen by the engine.
linux-host-path = $(if $(TESSARA_HOST_ROOT),$(patsubst $(ROOT)/%,$(TESSARA_HOST_ROOT)/%,$(1)),$(1))

linux-image: $(LX_INPUTS)
	@mkdir -p $(LX)
	docker build -t tessara-rv64-tools linux
	docker run --rm -v "$(call linux-host-path,$(ROOT)/linux):/src:ro" -v "$(call linux-host-path,$(DL)):/dl:ro" \
	  -v "$(call linux-host-path,$(LX)):/out" -v tessara-rv64-linux:/work tessara-rv64-tools /src/build.sh

define boot_rule
$(LX)/boot$(1).bin: linux/tessara_rv64.dts linux/boot.S sw/linux.mk
	@mkdir -p $(LX)
	@sed 's|BOOTARGS|$(BOOTARGS)$(2)|; s|DCACHE_KIB|$(DC_KIB)|' linux/tessara_rv64.dts | $(DTC) -q -I dts -O dtb -o $(LX)/tessara_rv64$(1).dtb
	@$(CROSS)gcc -march=rv64gc -mabi=lp64d -nostdlib -Ttext=$(STUB) -DDTB='"$(LX)/tessara_rv64$(1).dtb"' linux/boot.S -o $(LX)/boot$(1).elf
	@$(CROSS)objcopy -O binary $(LX)/boot$(1).elf $(LX)/boot$(1).bin
endef
$(eval $(call boot_rule,_d$(DC_KIB),))
$(eval $(call boot_rule,_selftest_d$(DC_KIB), selftest))

# boot to the self test and power off; add COSIM=1 for the lockstep comparison
linux-test linux: $(OPENSBI) $(LX)/Image
linux-test: $(SIM) $(LX)/boot_selftest_d$(DC_KIB).bin
	$(SIM) $(call LX_ARGS,$(LX)/boot_selftest_d$(DC_KIB).bin) $(if $(COSIM),--cosim) --stats --uart-log $(LX)/selftest.log $(LINUX_ARGS)
# interactive shell on this terminal (leave with Ctrl-])
linux: $(SIM) $(LX)/boot_d$(DC_KIB).bin
	$(SIM) $(call LX_ARGS,$(LX)/boot_d$(DC_KIB).bin) --stdin
.PHONY: linux-image linux-test linux
