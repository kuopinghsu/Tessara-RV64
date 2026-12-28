#!/usr/bin/env python3
"""All 4096 CSR addresses in M, S and U mode: read, write with patterns, read back; for the comparison with Spike.
gen_csr.py FIRST LAST SEED > file.S      the program covers the addresses FIRST..LAST"""
import random, sys
A, B, seed = (int(x, 0) for x in sys.argv[1:4]); R = random.Random(seed); o = []
def E(s): o.append("  " + s)
def pats(c, prv):
    p = [2**64 - 1, 0, 0x5555555555555555, 0xAAAAAAAAAAAAAAAA, R.getrandbits(64), R.getrandbits(64)]
    if 0x3A0 <= c < 0x3B0: p = [x & 0x7F7F7F7F7F7F7F00 | 0x1F for x in p]            # nothing locked, entry 0 stays open
    if c == 0x3B0: p = [2**64 - 1]
    if c == 0x180 and prv != 3: p = [(R.choice([1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15]) << 60) | R.getrandbits(60) for _ in p]   # reserved modes only: no effect
    if c in (0x300,): p = [x & ~(1 << 17) for x in p] + [m << 11 | R.getrandbits(11) | R.getrandbits(6) << 17 & ~(1 << 17) for m in range(4)]
    return p
def one(c, prv):
    E(f"csrrs s2, {c}, x0")
    if c in (0x180,) and prv == 3: E("li t1, 0")                                       # M mode does not translate
    for p in pats(c, prv):
        E(f"li t0, {p:#x}"); f = R.randrange(3)
        E(f"csrrw t1, {c}, t0"); E(f"csrrs t2, {c}, x0")
        if f == 0: E(f"csrrc t3, {c}, t1"); E(f"csrrs t2, {c}, x0")
        elif f == 1: E(f"csrrsi t3, {c}, {R.randrange(32) & (0x17 if c == 0x300 else 0x1f)}"); E(f"csrrci t2, {c}, {R.randrange(32)}")
    E(f"csrrw x0, {c}, s2"); E(f"csrrs t2, {c}, x0")
    E(f"csrrc t2, {c}, x0"); E(f"csrrsi t2, {c}, 0"); E(f"csrrci t2, {c}, 0")
    if c in (0x001, 0x002, 0x003): E("csrrs t3, mstatus, x0" if prv == 3 else "nop")
print("""  .option norelax
  .option norvc
  .globl _start
  .section .text.init, "ax"
_start:
  la   t0, trap
  csrw mtvec, t0
  li   t0, -1
  csrw pmpaddr0, t0
  li   t0, 0x1f
  csrw pmpcfg0, t0""")
# (name, privilege, FS, mcounteren, scounteren, STCE, TVM, mideleg)
modes = [("m", 3, 1, 0, 0, 0, 0, 0), ("mfs0", 3, 0, 0, 0, 1, 1, 0x2222), ("s0", 1, 1, 0, 0, 0, 1, 0), ("s1", 1, 1, 0xffffffff, 0, 1, 0, 0x2222), ("s2", 1, 0, R.getrandbits(32), 0, 1, 1, 0x222),
         ("u0", 0, 1, 0xffffffff, 0xffffffff, 1, 0, 0x222), ("u1", 0, 1, 0xffffffff, R.getrandbits(32), 1, 0, 0), ("u2", 0, 0, R.getrandbits(32), 0xffffffff, 0, 0, 0x222)]
for n, prv, fs, mc, sc, st, tvm, md in modes:
    E("csrw mie, x0"); E("csrw mip, x0"); E(f"li t0, {st << 63:#x}"); E("csrw 0x30A, t0"); E(f"li t0, {mc:#x}"); E("csrw mcounteren, t0"); E(f"li t0, {sc:#x}"); E("csrw scounteren, t0")
    E(f"li t0, {md:#x}"); E("csrw mideleg, t0"); E("csrw satp, x0"); E("la t0, trap"); E("csrw stvec, t0"); E("csrw medeleg, x0")
    E("li t0, 0x6000"); E("csrc mstatus, t0"); E(f"li t0, {(0x2000 if fs else 0) | tvm << 20:#x}"); E("csrs mstatus, t0")
    E("li t0, 0x1800"); E("csrc mstatus, t0"); E(f"li t0, {prv << 11:#x}"); E("csrs mstatus, t0"); E(f"la t0, 1f"); E("csrw mepc, t0"); E(f"la s10, end_{n}"); E("mret"); o.append("  .p2align 2\n1:")
    for c in range(A, B + 1):
        if c not in (0x5A8, 0x7A8): one(c, prv)                          # contexts of the triggers, which the core does not have
    E("ecall"); o.append("  .p2align 2"); o.append(f"end_{n}:")
    for c in ("mstatus", "mie", "mideleg", "medeleg", "stvec", "scounteren", "mcounteren", "satp", "0x30A", "0x14D", "sscratch", "sepc", "scause", "stval"): E(f"csrr t0, {c}")
print("\n".join(o)); print("""  li   t0, 1
  la   t1, tohost
  sd   t0, 0(t1)
1: j   1b
  .p2align 2
trap:
  csrr s3, mcause
  csrr s4, mepc
  csrr s5, mtval
  csrr s6, mstatus
  addi s7, s3, -8
  beqz s7, 2f
  addi s7, s3, -9
  beqz s7, 2f
  addi s7, s3, -11
  beqz s7, 2f
  addi s4, s4, 4
  csrw mepc, s4
  mret
2: csrw mepc, s10
  li   s4, 0x1800
  csrs mstatus, s4
  mret
  .section .tohost, "aw", @progbits
  .p2align 6
  .globl tohost
tohost: .dword 0
  .globl fromhost
fromhost: .dword 0""")
