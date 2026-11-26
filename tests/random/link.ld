/* Same addresses for RTL and QEMU so PC-relative results match.
   sig (128 B) is immediately followed by the 256 B buffer. */
ENTRY(_start)
SECTIONS
{
  . = 0x0;
  .text.reset : { KEEP(*(.text.reset)) }
  . = 0x10000;
  .text : { *(.text.main) *(.text.finish) *(.text*) }
  . = 0x18000;
  .sig : { KEEP(*(.sig)) }
  .data : { *(.data.buf) *(.data*) }
  . = 0x1A000;
  .tohost : { KEEP(*(.tohost)) }
}
