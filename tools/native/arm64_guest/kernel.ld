ENTRY(_start)
PHDRS { boot PT_LOAD FLAGS(5); }
SECTIONS {
    . = 0x40000;
    .text : { KEEP(*(.text.boot)) *(.text) } :boot
    /DISCARD/ : { *(.comment .note.GNU-stack) }
}
