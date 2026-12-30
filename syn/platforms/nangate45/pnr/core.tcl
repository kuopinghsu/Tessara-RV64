# What differs between the cores with 1, 2 and 4 issues, for the default sizes of everything else.  The memories are in macros.tcl.
# w, h: die in um; h8: height with 8 ways of the data cache, for more rows of its memories.  irf, frf: x y dx dy of the arrays of the register files (array.tcl), nirf, nfrf: least number of registers in them
# icq: data bits of the instruction cache, each with a register behind the memory
# All three have been through the layout up to step limits at 600 MHz.  ISSUE=1 and 4 follow the proportions of ISSUE=2: the same share of the die for the cells.
# This is for a data cache with 4 ways.  The floorplans with 8 ways only have their places, no layout was made with them.
set ISSUE [expr {[info exists ::env(ISSUE)] ? $::env(ISSUE) : 4}]
switch $ISSUE {
  1 { array set core {w 1549.83 h 2500.4 h8 3001.6 irf {535 1400 8.2 7.0} nirf 63 frf {40 1400 7.6 4.2} nfrf 64 icq 1024} }
  2 { array set core {w 1549.83 h 3228.4 h8 4230.8 irf {540 1430 8.4 7.0} nirf 95 frf {40 1500 7.6 4.2} nfrf 64 icq 1024} }
  4 { array set core {w 2828.15 h 3001.6 h8 3502.8 irf {1056 1440 11.2 7.0} nirf 127 frf {60 1500 7.6 4.2} nfrf 64 icq 2048} }
  default { puts "ERROR: ISSUE is 1, 2 or 4"; exit 1 }
}
