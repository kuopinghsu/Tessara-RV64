#!/bin/bash
# Cycles of every benchmark for several simulator binaries: cmp_bench.sh sim1 sim2 ...
cd "$(dirname "$0")/.."
for b in dhrystone median multiply qsort rsort towers vvadd memcpy spmv mm; do
  printf "%-10s" $b
  for s in "$@"; do printf " %9s" "$($s --mem 16 --quiet --lat 60 build/bench/$b.elf 2>&1 | sed -n 's/^PASS.*cycles \([0-9]*\).*/\1/p;s/^FAIL.*/FAIL/p' | head -1)"; done; echo
done
