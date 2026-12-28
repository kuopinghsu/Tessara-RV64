/* Embench-IoT: one section per function and object, those that nothing uses are left out */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text.init : { KEEP(*(.text.init)) }
  . = ALIGN(0x1000);
  .tohost : { KEEP(*(.tohost)) }
  . = ALIGN(0x1000);
  .text : { *(.text .text.*) }
  . = ALIGN(64);
  .rodata : { *(.rodata .rodata.*) }
  . = ALIGN(64);
  .data : { *(.data .data.*) }
  .sdata : { __global_pointer$ = . + 0x800; *(.srodata .srodata.*) *(.sdata .sdata.*) }
  .sbss : { *(.sbss .sbss.*) *(.scommon) }
  .bss : { *(.bss .bss.*) *(COMMON) }
  . = ALIGN(64);
  _end = .;
  end = .;
}
