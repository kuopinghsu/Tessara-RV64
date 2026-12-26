/* FreeRTOS programs: everything in RAM at 0x80000000.  Code and constants fill whole pages, so that PMP can cover them. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS
{
  . = 0x80000000;
  __text_start = .;
  .text   : { KEEP(*(.text.init)) *(.text .text.*) }
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) . = ALIGN(4096); }
  __text_end = .;
  .init_array : { KEEP(*(SORT(.init_array.*))) KEEP(*(.init_array)) }
  .data   : { *(.data .data.*) }
  .sdata  : { __global_pointer$ = . + 0x800; *(.sdata .sdata.*) }
  .sbss   : { *(.sbss .sbss.*) }
  .bss    : { *(.bss .bss.*) *(COMMON) }
  . = ALIGN(16);
  . += 0x8000;
  __stack_top = .;
  __heap_start = .;
  . += 0x100000;
  __heap_end = .;
  _end = .;
}
