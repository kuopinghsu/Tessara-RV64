# Linux boot image: OpenSBI fw_dynamic + kernel Image (initramfs inside) + device tree
LX       := $(BUILD)/linux
OPENSBI  ?= $(HOME)/riscv-gnu-toolchain/qemu/pc-bios/opensbi-riscv64-generic-fw_dynamic.bin
DTC      ?= dtc
BOOTARGS ?= earlycon=sbi console=ttyS0
STUB     := 0x87e00000
LX_ARGS   = --mem 128 --bin $(OPENSBI)@0x80000000 --bin $(LX)/Image@0x80200000 --bin $(1)@$(STUB) --boot $(STUB)

linux-image:
	@mkdir -p $(LX)
	docker build -t tessara-rv64-tools linux
	docker run --rm -v $(ROOT)/linux:/src:ro -v $(BUILD)/dl:/dl:ro -v $(LX):/out -v tessara-rv64-linux:/work tessara-rv64-tools /src/build.sh

define boot_rule
$(LX)/boot$(1).bin: linux/tessara_rv64.dts linux/boot.S sw/linux.mk
	@mkdir -p $(LX)
	@sed 's|BOOTARGS|$(BOOTARGS)$(2)|' linux/tessara_rv64.dts | $(DTC) -q -I dts -O dtb -o $(LX)/tessara_rv64$(1).dtb
	@$(CROSS)gcc -march=rv64gc -mabi=lp64d -nostdlib -Ttext=$(STUB) -DDTB='"$(LX)/tessara_rv64$(1).dtb"' linux/boot.S -o $(LX)/boot$(1).elf
	@$(CROSS)objcopy -O binary $(LX)/boot$(1).elf $(LX)/boot$(1).bin
endef
$(eval $(call boot_rule,,))
$(eval $(call boot_rule,_selftest, selftest))

# boot to the self test and power off; add COSIM=1 for the lockstep comparison
linux-test: $(SIM) $(LX)/boot_selftest.bin
	$(SIM) $(call LX_ARGS,$(LX)/boot_selftest.bin) $(if $(COSIM),--cosim) --stats --uart-log $(LX)/selftest.log $(LINUX_ARGS)
# interactive shell on this terminal (leave with Ctrl-])
linux: $(SIM) $(LX)/boot.bin
	$(SIM) $(call LX_ARGS,$(LX)/boot.bin) --stdin
.PHONY: linux-image linux-test linux
