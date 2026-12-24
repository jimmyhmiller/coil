ENTRY(_start)
SECTIONS {
  . = 0x10000;
  .text : {
    KEEP(*(.text.boot))
    *(.text*)
  }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  . = ALIGN(16);
  __bss_start = .;
  .bss : { *(.bss*) *(COMMON) }
  . = ALIGN(16);
  __bss_end = .;
  . = . + 0x10000;
  . = ALIGN(16);
  _stack_top = .;
}
