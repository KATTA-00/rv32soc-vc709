/* rvOS memory layout in 128 KiB RAM at 0x0. */
OUTPUT_ARCH(riscv)
ENTRY(_start)

SECTIONS
{
  . = 0x0;
  .text : {
    KEEP(*(.text.start))
    *(.text .text.*)
  }
  .rodata : {
    *(.rodata .rodata.* .srodata .srodata.*)
  }
  . = ALIGN(4);
  __uro_end = .;            /* end of the user-readable/executable region (PMP entry 0) */

  /* User code runs with no access to .data/.bss, so it must not have any. */
  .udata : { *user.o(.data .data.* .sdata .sdata.* .bss .bss.* .sbss .sbss.* COMMON) }
  ASSERT(SIZEOF(.udata) == 0, "user.c must not define writable globals")

  /* A reset (CPU_RESET on the board) restarts the core without reloading
     RAM, and start.S only clears .bss. Initialised writable data would keep
     its old value across the reset, so the kernel must not have any. */
  .data : { *(.data .data.* .sdata .sdata.*) }
  ASSERT(SIZEOF(.data) == 0, "kernel must not use initialised writable data (not reloaded on reset)")
  .bss (NOLOAD) : {
    . = ALIGN(4);
    __bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4);
    __bss_end = .;
  }

  . = ALIGN(4096);          /* NAPOT regions must be naturally aligned */
  .taskmem (NOLOAD) : { __taskmem_start = .; . += 8 * 4096; }
  .kstack (NOLOAD) : { . = ALIGN(16); . += 4096; __kstack_top = .; }
  ASSERT(. <= 0x20000, "image does not fit in 128 KiB RAM")
  ASSERT(. <= 0x10000, "kernel overlaps the program slot at 0x10000 (APP_BASE in sys.h)")

  /DISCARD/ : { *(.comment) *(.eh_frame) *(.note*) }
}
