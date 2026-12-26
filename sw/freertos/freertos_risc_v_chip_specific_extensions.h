/* Tessara-RV64: a CLINT, and the 32 floating-point registers and fcsr as additional context of a task */
#ifndef FREERTOS_RISC_V_EXTENSIONS_H
#define FREERTOS_RISC_V_EXTENSIONS_H

#define portasmHAS_SIFIVE_CLINT        1
#define portasmHAS_MTIME               1
#define portasmADDITIONAL_CONTEXT_SIZE 33

#ifdef __ASSEMBLER__
.macro portasmSAVE_ADDITIONAL_REGISTERS
    addi sp, sp, -(portasmADDITIONAL_CONTEXT_SIZE * portWORD_SIZE)
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fsd  f\r, (1 + \r) * portWORD_SIZE(sp)
    .endr
    frcsr t0
    sd   t0, 33 * portWORD_SIZE(sp)
.endm

.macro portasmRESTORE_ADDITIONAL_REGISTERS
    ld   t0, 33 * portWORD_SIZE(sp)
    fscsr t0
    .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fld  f\r, (1 + \r) * portWORD_SIZE(sp)
    .endr
    addi sp, sp, (portasmADDITIONAL_CONTEXT_SIZE * portWORD_SIZE)
.endm
#endif
#endif
