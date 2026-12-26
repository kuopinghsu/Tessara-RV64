# Positions of the memories: lower left corner in um, orientation.  Sizes are those of the OpenRAM macros.
# For the default core (ISSUE=2, BTB=1024); other options have other memories.
# Pins of a macro with one port (R0): data at the bottom edge, address, enable and clock at the left edge near the bottom.
# With two ports: write port as before, read data at the top edge, read address mostly at the right edge.
#
# Three blocks from the bottom to the top: fetch, core, load/store.  In the fetch and the load/store block the caches stand
# left and right of the logic, in pairs with the data pins towards a common channel for the registers behind them, and
# with the address pins towards the logic in the middle.
set w 464.415; set h 227.66                      ;# lvram_dc_dat
set xl 10.45; set xr [expr {$opt(w) - 10.45 - $w}]; set g 14.0                                       ;# strip beside the caches: with the margins of the rows, 10 um for the widest buffer (9.31)
set xc [expr {$xl + $w + $g}]; set xe [expr {$xr - $g}]
set ch 28.0; set p [expr {2 * $h + $ch}]         ;# channel, height of a pair
proc pair {side y a b} { upvar xl xl xr xr h h ch ch       ;# a below, b above the channel
  if {$side eq "l"} { put $a $xl $y R180; put $b $xl [expr {$y + $h + $ch}] MY } else { put $a $xr $y MX; put $b $xr [expr {$y + $h + $ch}] R0 } }
# ---- fetch: the next address goes from the predictor to all of these memories in one cycle
set y0 11.2; set yt [expr {$y0 + $p + 16.8}]; set y1 [expr {$yt + 163.93 + 21.0}]; set ye [expr {$y1 + $p}]
pair l $y0 {g_icw[0].g_b[0].u_ic_dat} {g_icw[1].g_b[0].u_ic_dat}; pair l $y1 {g_icw[2].g_b[0].u_ic_dat} {g_icw[3].g_b[0].u_ic_dat}
pair r $y0 {g_icw[4].g_b[0].u_ic_dat} {g_icw[5].g_b[0].u_ic_dat}; pair r $y1 {g_icw[6].g_b[0].u_ic_dat} {g_icw[7].g_b[0].u_ic_dat}
set tw [expr {229.72 + 3.0}]                     ;# too close for cells between two of them: these would get no supply strap
put {g_bp[0].g_tage[0].u_tage} [expr {$xl + $w - 229.72 - $tw}] $yt R0; put {g_bp[0].g_tage[1].u_tage} [expr {$xl + $w - 229.72}] $yt R0
put {g_bp[0].g_tage[2].u_tage} $xr $yt MY; put {g_bp[0].g_tage[3].u_tage} [expr {$xr + $tw}] $yt MY
put {g_bp[0].g_btb[0].g_m[0].u_btb} $xc $y0 R0
put {g_bp[0].g_btb[1].g_m[0].u_btb} $xc [expr {$ye - 244.05}] MX
put {g_bp[0].u_bht} [expr {$xe - 232.65}] [expr {($y0 + $ye - 299.13) / 2}] R0
put u_ic_tag [expr {($opt(w) - 733.31) / 2}] [expr {$ye + 21.0}] R0
# ---- load and store: copy 0 (load port 0) on the left, copy 1 on the right, tags in the middle; the second level TLB at the top edge
set yl [expr {$opt(h) - 11.2 - 261.665}]; set y3 [expr {$yl - 28.0 - $p}]; set y2 [expr {$y3 - 16.8 - $p}]
put u_stlb $xl $yl R0
foreach {c s} {0 l 1 r} {
  pair $s $y2 "g_dcc\[$c\].g_w\[0\].u_dc_dat" "g_dcc\[$c\].g_w\[1\].u_dc_dat"
  pair $s $y3 "g_dcc\[$c\].g_w\[2\].u_dc_dat" "g_dcc\[$c\].g_w\[3\].u_dc_dat" }
put {g_dcc[0].u_dc_tag} $xc [expr {$yl - 28.0 - 133.425}] MX
put {g_dcc[1].u_dc_tag} [expr {$xe - 278.405}] [expr {$yl - 28.0 - 133.425}] R180
