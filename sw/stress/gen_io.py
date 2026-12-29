#!/usr/bin/env python3
"""Random mix of device and memory accesses under timer interrupts, M mode or S mode with Sv39.  usage: gen_io.py SEED"""
import random, sys
seed = int(sys.argv[1]); R = random.Random(seed); out = []; n = [0]
SV = R.random() < 0.5
BIG = R.choice([0, .5, .9])
def E(s): out.append("    " + s)
XR = ["x%d" % i for i in range(10, 28)]
x = lambda: R.choice(XR)
def lab(): n[0] += 1; return "L%d" % n[0]
def dev(sz):
    k = R.random()
    if k < .3: return "%d(x4)" % (7 if sz == 1 else {2: 6, 4: 4, 8: 0x18}[sz])          # UART
    if k < .6: return "%d(x5)" % (R.randrange(0, 64) & -sz)
    return "%d(x6)" % (R.randrange(0, 8) & -sz)
def mem(sz):
    if R.random() < BIG:                                  # many lines: evictions
        E("li x29, %d" % (R.randrange(0, 512) * 64 + (R.randrange(0, 64) & -8))); E("add x29, x29, x7"); return "%d(x29)" % (R.randrange(0, 8) & -sz)
    if R.random() < .7: return "%d(x3)" % (R.randrange(0, 128) & -sz)
    E("andi x29, %s, 0x7f8" % x()); E("add x29, x29, x3"); return "%d(x29)" % (R.randrange(0, 8) & -sz)
LD = {1: ["lb", "lbu"], 2: ["lh", "lhu", "flh", "flh"], 4: ["lw", "lwu", "flw"], 8: ["ld", "ld", "fld"]}
ST = {1: ["sb"], 2: ["sh", "fsh"], 4: ["sw", "sw", "fsw"], 8: ["sd", "sd", "fsd"]}
def rg(i): return "f%d" % R.randrange(32) if i[0] == "f" else x()
def slow():
    k = R.random()
    if k < .5: E("%s x29, %s, %s" % (R.choice(["div", "mul", "remw"]), x(), x()))
    else: E("ld x29, %d(x7)" % (R.randrange(0, 512) * 64 & 2047)); 
    E("and x29, x29, x0")
def op(d=0):
    k = R.random(); s = R.choice([1, 2, 2, 2, 4, 8])
    if k < .17: i = R.choice(LD[s]); E("%s %s, %s" % (i, rg(i), dev(s)))
    elif k < .34: i = R.choice(ST[s]); E("%s %s, %s" % (i, rg(i), dev(s)))
    elif k < .46: a = mem(s); i = R.choice(LD[s]); E("%s %s, %s" % (i, rg(i), a))
    elif k < .58: a = mem(s); i = R.choice(ST[s]); E("%s %s, %s" % (i, rg(i), a))
    elif k < .63:                                     # late device address
        slow(); b = R.choice(["x4", "x6", "x6"]); E("add x29, x29, %s" % b); z = R.choice([1, 4]); o = 7 if b == "x4" and z == 1 else 4
        i = R.choice(LD[z] + ST[z]); E("%s %s, %d(x29)" % (i, rg(i), o))
    elif k < .66:                                     # late store, loads behind it
        slow(); E("add x29, x29, x3"); i = R.choice(ST[s]); E("%s %s, %d(x29)" % (i, rg(i), R.randrange(0, 64) & -s))
        for _ in range(R.randrange(1, 5)): z = R.choice([1, 2, 4, 8]); i = R.choice(LD[z]); E("%s %s, %d(x3)" % (i, rg(i), R.randrange(0, 64) & -z))
    elif k < .74:
        t = lab(); E("%s %s, %s, %s" % (R.choice(["beq", "bne", "bltu", "bge"]), x(), x(), t))
        for _ in range(R.randrange(1, 5)): 
            if d < 3: op(d + 1)
        out.append(t + ":")
    elif k < .78:                                     # unpredictable branch over device accesses
        t = lab(); slow(); E("add x29, x29, x3"); E("lbu x29, %d(x29)" % R.randrange(64)); E("andi x29, x29, 1"); E("%s x29, %s" % (R.choice(["beqz", "bnez"]), t))
        for _ in range(R.randrange(1, 4)): i = R.choice(LD[s] + ST[s]); E("%s %s, %s" % (i, rg(i), dev(s)))
        out.append(t + ":")
    elif k < .81: E(R.choice(["fence", "fence w, r", "fence o, i", "fence.tso", "fence i, r"]))
    elif k < .84:
        E("addi x29, x3, %d" % (R.randrange(0, 32) * 8)); w = R.choice([".w", ".d"]); 
        if R.random() < .5: E("%s%s %s, %s, (x29)" % (R.choice(["amoadd", "amoswap", "amominu", "amomax"]), w, R.choice([x(), "x0"]), x()))
        else:
            E("lr%s %s, (x29)" % (w, x()))
            if R.random() < .3: E("sd %s, 0(x29)" % x())
            E("sc%s %s, %s, (x29)" % (w, R.choice([x(), "x0"]), x()))
            if R.random() < .3: E("sc%s %s, %s, (x29)" % (w, R.choice([x(), "x0"]), x()))
    elif k < .87: E("csrr %s, %s" % (x(), R.choice(["time", "cycle", "sip", "sstatus"])))
    elif k < .88: E(R.choice(["fence.i", "sfence.vma", "csrw sscratch, x10", "ecall", ".word 0xfffffffb"]))
    elif k < .90: E("ld %s, 0(x8)" % x())              # access fault or page fault
    elif k < .91: E("lw %s, %d(x5)" % (x(), R.choice([1, 2, 3])))     # misaligned
    else: E("%s %s, %s, %s" % (R.choice(["add", "xor", "mul", "sub"]), x(), x(), x()))
N = R.randrange(100, 300)
E("li x9, %d" % R.randrange(3, 9)); out.append("loop:")
for _ in range(N): op()
E("addi x9, x9, -1"); E("beqz x9, 1f"); E("la x29, loop"); E("jr x29"); out.append("1:")
E("fence"); E("li x17, 93"); E("ecall")
body = "\n".join(out); tick = R.choice([8, 12, 20, 40])
print("""  .option norelax
  .option norvc
  .globl _start
  .text
_start:
  la   t0, trap
  csrw mtvec, t0
  li   t0, 0x1f
  csrw pmpcfg0, t0
  li   t0, -1
  csrw pmpaddr0, t0
  csrw mcounteren, t0
  csrw scounteren, t0
  li   t0, 0x6000
  csrs mstatus, t0
  li   t0, 1 << 63
  csrs menvcfg, t0
  la   sp, save
  csrw mscratch, sp
  # Sv39: identity gigapages 0, 2; page 3 not mapped
  la   t0, root
  li   t1, 0xc7
  sd   t1, 0(t0)
  li   t1, (0x80000000 >> 2) | 0xcf
  sd   t1, 16(t0)
  srli t0, t0, 12
  li   t1, 8 << 60
  or   t0, t0, t1
  csrw satp, t0
  sfence.vma
  csrr t0, time
  addi t0, t0, %d
  csrw stimecmp, t0
  li   t0, 0x20
  csrw mie, t0
  li   x3, 0
  .irp r, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  fmv.d.x f\\r, x3
  .endr
  .irp r, 10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28
  li   x\\r, 0x123456789abcdef * (\\r + 3)
  .endr
  la   x3, buf
  li   x4, 0x10000000
  li   x5, 0x0c000000
  li   x6, 0x02004000
  la   x7, big
  li   x8, %s

  li   x29, 0x1800
  csrc mstatus, x29
  li   x29, %s
  csrs mstatus, x29
  la   x29, main
  csrw mepc, x29
  mret
main:
%s
9: j 9b
  .balign 4
trap:
  csrrw sp, mscratch, sp
  sd   t0, 0(sp)
  sd   t1, 8(sp)
  sd   t2, 16(sp)
  csrr t0, mcause
  bltz t0, irq
  csrr t1, mtval
  li   t1, 9
  beq  t0, t1, 2f
  li   t1, 11
  bne  t0, t1, 1f
2: li  t1, 93
  bne  x17, t1, 1f
  li   t0, 1
  la   t1, tohost
  sd   t0, 0(t1)
3: j   3b
1: csrr t0, mepc
  addi t0, t0, 4
  csrw mepc, t0
  j    ret
irq:                            # accesses to devices in the handler, too
  li   t1, 0x0c000040
  lw   t0, 0(t1)
  addi t0, t0, 1
  sw   t0, 0(t1)
  lw   t2, 0(t1)
  csrr t0, time
  addi t0, t0, %d
  csrw stimecmp, t0
ret:
  ld   t0, 0(sp)
  ld   t1, 8(sp)
  ld   t2, 16(sp)
  csrrw sp, mscratch, sp
  mret
  .section .tohost, "aw", @progbits
  .balign 64
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0
  .data
  .balign 4096
root: .space 4096
buf: .space 4096
save: .space 256
  .balign 4096
big: .space 32768
""" % (tick, "0xc0000000" if SV else "0xc0000000", "0x880" if SV else "0x1880", body, tick))
