  .option norelax
  .option norvc
  .section .text.init, "ax"
  .globl _start
_start:
  la t0, fail
  csrw mtvec, t0
  la s0, target
  la s3, other_line
  li s1, 0x7fffffffffffffff
  li s2, 3
  ld t0, 0(s0)
  fence rw,rw
  li s4, 16
  .balign 32
data_loop:
  divu t2, s1, s2
  sd t2, 0(s0)
data_reader:
  ld a3, 0(s0)
  bne a3, t2, fail
  addi s4, s4, -1
  bnez s4, data_loop
  fence rw,rw
  li s4, 32
  .balign 32
address_loop:
  divu t2, s1, s2
  and t2, t2, x0
  add t2, t2, s0
  sd s4, 0(t2)
address_reader:
  ld a3, 0(s0)
  bne a3, s4, fail
  addi s4, s4, -1
  bnez s4, address_loop
  fence rw,rw
  divu t2, s1, s2
  sb t2, 0(s0)
partial_reader:
  ld a3, 0(s0)
  andi a3, a3, 255
  andi t3, t2, 255
  bne a3, t3, fail
  fence rw,rw
cache_reader:
  ld a3, 0(s3)
  bne a3, s2, fail
  li a0, 1
  j finish
fail:
  li a0, 3
finish:
  la t0, tohost
1:
  sd a0, 0(t0)
  j 1b
  .data
  .balign 64
target:
  .dword 0
  .balign 4096
other_line:
  .dword 3
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost:
  .dword 0
