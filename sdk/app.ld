/* Programs uploaded to rvOS (rvrun) run from the 64 KiB program slot at
 * 0x10000 (APP_BASE/APP_SIZE in sw/sys.h). Layout of the slot:
 *
 *   .text .rodata .data | copy of .data | .bss | heap ->        <- stack
 *   ^ 0x10000                                                 0x20000 ^
 *
 * The uploaded image ends after .data. On the first run after an upload
 * crt0 saves .data into the copy area; on later runs it restores it from
 * there, and it always clears .bss, so a program can be run again without
 * uploading it again. Works with GNU ld and LLD. */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY { SLOT (rwx) : ORIGIN = 0x10000, LENGTH = 64K }

SECTIONS
{
  .text : {
    KEEP(*(.text.start))
    *(.text .text.*)
  } > SLOT
  .rodata : {
    *(.rodata .rodata.* .srodata .srodata.*)
    . = ALIGN(4);
    PROVIDE_HIDDEN(__preinit_array_start = .);
    KEEP(*(.preinit_array))
    PROVIDE_HIDDEN(__preinit_array_end = .);
    PROVIDE_HIDDEN(__init_array_start = .);
    KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*)))
    KEEP(*(.init_array))
    PROVIDE_HIDDEN(__init_array_end = .);
    PROVIDE_HIDDEN(__fini_array_start = .);
    KEEP(*(SORT_BY_INIT_PRIORITY(.fini_array.*)))
    KEEP(*(.fini_array))
    PROVIDE_HIDDEN(__fini_array_end = .);
  } > SLOT
  .data : {
    . = ALIGN(4);
    __data_start = .;
    *(.sdata .sdata.* .data .data.*)
    . = ALIGN(4);
    __data_end = .;
  } > SLOT
  __global_pointer$ = __data_start + 0x800;
  .data_copy (NOLOAD) : {
    __data_copy = .;
    . += SIZEOF(.data);
  } > SLOT
  .bss (NOLOAD) : {
    . = ALIGN(4);
    __bss_start = .;
    *(.sbss .sbss.* .bss .bss.* COMMON)
    . = ALIGN(4);
    __bss_end = .;
  } > SLOT

  . = ALIGN(16);
  end = .;                            /* heap starts here (_sbrk) */
  _end = .;
  __stack_top = ORIGIN(SLOT) + LENGTH(SLOT);
  ASSERT(end <= __stack_top - 4096,
         "program too big: code + data + bss must leave at least 4 KiB of stack in the 64 KiB slot")

  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
