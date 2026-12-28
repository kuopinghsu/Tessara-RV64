/* Boot program: code and constants in the lower half of the boot memory, which cannot be written, data in the upper half */
ENTRY(_start)
MEMORY { rom (rx) : ORIGIN = 0xC0000000, LENGTH = 16K  ram (rw) : ORIGIN = 0xC0004000, LENGTH = 16K }
SECTIONS {
  .text : { *(.text.init) *(.text .text.*) *(.rodata .rodata.* .srodata .srodata.*) } > rom
  .data : { *(.data .data.* .sdata .sdata.*) } > ram
  ASSERT(SIZEOF(.data) == 0, "the boot program must not have initialized variables")
  .bss (NOLOAD) : ALIGN(8) { _bss = .; *(.bss .bss.* .sbss .sbss.* COMMON) . = ALIGN(8); _end = .; } > ram
  _stack = ORIGIN(ram) + LENGTH(ram);
  /DISCARD/ : { *(.note .note.* .comment .riscv.attributes) }
  ASSERT(_start == ORIGIN(rom), "_start is not at the beginning")
}
