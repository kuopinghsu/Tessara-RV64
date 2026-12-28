/* Program for the DDR4 */
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text : { *(.text.init) *(.text .text.*) *(.rodata .rodata.* .srodata .srodata.*) }
  .data : ALIGN(64) { *(.data .data.* .sdata .sdata.*) }
  .bss (NOLOAD) : ALIGN(64) { _bss = .; *(.bss .bss.* .sbss .sbss.* COMMON) . = ALIGN(8); _end = .; }
  . = ALIGN(16) + 0x4000;
  _stack = .;
  /DISCARD/ : { *(.note .note.* .comment .riscv.attributes) }
  ASSERT(_start == 0x80000000, "_start is not at the beginning")
}
