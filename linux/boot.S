# First instructions after reset for the Linux image: enter OpenSBI fw_dynamic
# with a0 = hart, a1 = device tree, a2 = struct fw_dynamic_info.
    .section .text
    .globl _start
_start:
    csrr a0, mhartid
    la   a1, dtb
    la   a2, info
    li   t0, 0x80000000
    jr   t0
    .p2align 3
info:
    .dword 0x4942534f           # magic "OSBI"
    .dword 2                    # version
    .dword 0x80200000           # next stage: Linux Image
    .dword 1                    # S mode
    .dword 0                    # options
    .dword 0                    # boot hart
    .p2align 4
dtb:
    .incbin DTB
