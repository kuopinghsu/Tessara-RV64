#!/usr/bin/env python3
"""Correct tests of riscv-arch-test (commit 2b1d76fb) that do not suit choices which the specification leaves to Tessara-RV64.
Can be run again.

usage: fix_tests.py TESTS_DIRECTORY
"""
import pathlib
import re
import sys

tests = pathlib.Path(sys.argv[1])

# 4096 does not fit into addi; ADDI_BIG is in rvmodel_macros.h
for f in tests.glob("priv/pmp/pmp64/**/*.S"):
    s = f.read_text()
    n = "\n".join(l if re.match(r"\s*addi[^/]*,\s*\d+\s*//", l) else re.sub(r"^(\s*)addi(\s.*\b(?:g|REGION_SIZE)\b)", r"\1ADDI_BIG\2", l)
                  for l in s.split("\n"))
    if n != s:
        f.write_text(n)

# pmpcfg0 is only written in a block that is left out for regions of 4 KiB and more, so the page tables stay readable for all
CFG = """  .if (RVMODEL_PMP_GRAIN >= 10)
  LI (t2, PMP_GLOBAL_RWX | PMP0CFG_X)
  write_pmpcfg0:
  RVTEST_SIGUPD_CSR_WRITE(pmpcfg0, t2, write_pmpcfg0, write_pmpcfg0_str)
  .endif
"""
for f in [*tests.glob("priv/SvPMP/sv*_pmp_on_pte_?mode.S"), *tests.glob("priv/SvPMPZicbo/sv*_pmp_on_pte_zicbo[mz]_?mode.S")]:
    s = f.read_text()
    skipped = re.search(r"\n *\.if \(?RVMODEL_PMP_GRAIN < 10\)?.*?\n *\.endif", s, re.S)
    if CFG in s or not skipped:
        continue
    end = skipped.end()
    at = s.index("CSRW(pmpaddr0, t2)\n", end) + len("CSRW(pmpaddr0, t2)\n")
    f.write_text(s[:at] + CFG + s[at:])

# switched off because the usual reference model, Sail, does not know these page table entries; Spike does
for d in ("Svnapot", "Svpbmt", "SvZicbo"):
    for f in tests.glob("priv/%s/sv39_*.S" % d):
        s = f.read_text()
        n = re.sub(r"(REQUIRED_EXTENSIONS: \[.*), NORUN\]", r"\1]", s)
        if n != s:
            f.write_text(n)

# two of the 16 entries of a page of 64 KiB are not valid here, and the test counts on a TLB that has seen a good one before.  A
# processor may use either; the specification wants all 16 to be equal
for f in tests.glob("priv/Svnapot/sv39_Svnapot_?mode.S"):
    s = f.read_text()
    good = re.search(r"\(PTE_N \| \(1 << 13\)[^()]*\)", s).group(0)
    f.write_text(re.sub(r"\(PTE_D [^()]*\)(?=, \(va_data\+0x[2F]000\), LEVEL0\))", good, s))

f = tests / "priv/Sm/Sm-00.S"
if f.exists():
    s = f.read_text()
    # reads time directly after a store to mtime; only a fence puts these in order
    s = re.sub(r"(# write mtime = 42 using memory-mapped I/O\n)(?!  fence)", r"\1  fence\n", s)
    f.write_text(s)
