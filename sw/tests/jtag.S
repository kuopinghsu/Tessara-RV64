# Target of sim/jtag_test.py: the debugger stops it at the labels.  It has to end in the same way with and without a debugger.
  .option norelax
  .globl _start, loop, func, after_func, seq, seq_end, trap, smode, umode, uend, wfi_next, data, fdata, go, go_flag, block
  .section .text.init, "ax"
_start:
  .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  li    x\r, 0                    # any value after power-up; the debugger reads all of them
  .endr

  la    t0, trap
  csrw  mtvec, t0
  li    t0, 0x1f
  csrw  pmpcfg0, t0               # everything is open for S and U
  li    t0, -1
  csrw  pmpaddr0, t0
  li    t0, 0x2000
  csrs  mstatus, t0
  .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  fmv.d.x f\r, zero
  .endr
  la    s0, data
  li    s1, 0x1234567890abcdef
  li    s2, 0
  la    t1, fdata
  fld   f1, 0(t1)
  fld   f31, 8(t1)
  li    x31, 0x31313131
go:                               # waits until the debugger writes a number to go_flag
  la    t1, go_flag
loop:
  addi  s2, s2, 1
  ld    t2, 0(t1)
  beqz  t2, loop

  li    a0, 5
  call  func
after_func:
  mv    s3, a0

seq:                              # one step for each of these
  li    t0, 7
  csrw  mscratch, t0
  csrr  t3, mscratch
  sd    t3, 16(s0)
  ld    t4, 16(s0)
  addi  s7, s0, 16
  amoadd.d t5, t4, (s7)
  lr.d  t5, (s7)
  sc.d  t6, t4, (s7)
  beq   t4, t0, 1f
  j     fail
1:
  mul   t4, t4, t0
  fadd.d f2, f1, f31
  fence.i
  fence
  c.addi t4, 1
  jal   ra, 2f
2:
  ecall                           # the step ends in the handler
  sfence.vma
seq_end:
  wfi                             # nothing wakes it: only the debugger goes on
wfi_next:
  la    t0, smode
  csrw  mepc, t0
  li    t0, 0x1800
  csrc  mstatus, t0
  li    t0, 0x0800
  csrs  mstatus, t0
  mret
smode:
  addi  s4, s4, 1
  la    t0, umode
  csrw  sepc, t0
  li    t0, 0x100
  csrc  sstatus, t0
  sret
umode:
  addi  s5, s5, 1
  addi  s5, s5, 1
  ecall                           # cause 8: back to machine mode at uend
uend:
  li    t0, 30000                  # the debugger halts it here a few times
3:
  addi  t0, t0, -1
  addi  s6, s6, 1
  bnez  t0, 3b
  li    a0, 3
  li    t1, 14                    # func doubles and adds 4
  bne   s3, t1, out
  li    a0, 5
  li    t1, 2
  bne   s5, t1, out
  li    a0, 7
  li    t1, 30000
  bne   s6, t1, out
  li    a0, 1
  j     out
fail:
  li    a0, 11
out:
  la    t0, tohost
4:
  sd    a0, 0(t0)
  j     4b

func:
  add   a0, a0, a0
  addi  a0, a0, 4
  ret

  .balign 4
trap:                             # skips the instruction; an ecall from user mode goes on in machine mode
  csrr  t6, mcause
  addi  t6, t6, -8
  bnez  t6, 5f
  li    t6, 0x1800
  csrs  mstatus, t6
5:
  csrr  t6, mepc
  addi  t6, t6, 4
  csrw  mepc, t6
  mret

  .data
  .balign 64
data:   .dword 0x1122334455667788, 0x99aabbccddeeff00, 0, 0
fdata:  .double 1.5, -2.25
go_flag: .dword 0
block:
  .set  i, 0
  .rept 32
  .dword i * 0x0101010101010101
  .set  i, i + 1
  .endr
  .space 4096
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .balign 64
  .globl fromhost
fromhost: .dword 0
