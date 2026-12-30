# Positions of the memories: lower left corner in um, orientation.  Sizes are those of the OpenRAM macros.
# For the default sizes of the cores with 1, 2 and 4 issues, and 4 or 8 ways of the data cache (ways, from floorplan.tcl); other
# options (BTB=4096, LV_IC_WAYS) have other memories.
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
proc dc_tags {copies} { upvar xc xc xe xe yl yl ways ways   ;# below the second level TLB, copy 0 on the left, copy 1 on the right; ways 4 to 7 below ways 0 to 3
  foreach c $copies { for {set t 0} {$t < $ways / 4} {incr t} { set y [expr {$yl - ($t + 1) * (28.0 + 133.425)}]
    if {$c == 0} { put "g_dcc\[$c\].g_t\[$t\].u_dc_tag" $xc $y MX } else { put "g_dcc\[$c\].g_t\[$t\].u_dc_tag" [expr {$xe - 278.405}] $y R180 } } } }
if {$ISSUE != 4} {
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
}
if {$ISSUE == 2} {
# ---- load and store: copy 0 (load port 0) on the left, copy 1 on the right, tags in the middle; the second level TLB at the top edge
set yl [expr {$opt(h) - 11.2 - 261.665}]; set y3 [expr {$yl - 28.0 - $p}]; set y2 [expr {$y3 - 16.8 - $p}]
put u_stlb $xl $yl R0
foreach {c s} {0 l 1 r} {
  pair $s $y2 "g_dcc\[$c\].g_w\[0\].u_dc_dat" "g_dcc\[$c\].g_w\[1\].u_dc_dat"
  pair $s $y3 "g_dcc\[$c\].g_w\[2\].u_dc_dat" "g_dcc\[$c\].g_w\[3\].u_dc_dat"
  for {set n 4} {$n < $ways} {incr n 2} {                    ;# more ways: more pairs below
    pair $s [expr {$y2 - ($n / 2 - 1) * (16.8 + $p)}] "g_dcc\[$c\].g_w\[$n\].u_dc_dat" "g_dcc\[$c\].g_w\[[expr {$n + 1}]\].u_dc_dat" } }
dc_tags {0 1}
} elseif {$ISSUE == 1} {
# ---- load and store with 1 issue: one copy, half of it on each side
set yl [expr {$opt(h) - 11.2 - 261.665}]; set y3 [expr {$yl - 28.0 - $p}]
put u_stlb $xl $yl R0
pair l $y3 {g_dcc[0].g_w[0].u_dc_dat} {g_dcc[0].g_w[1].u_dc_dat}; pair r $y3 {g_dcc[0].g_w[2].u_dc_dat} {g_dcc[0].g_w[3].u_dc_dat}
if {$ways == 8} { set y2 [expr {$y3 - 16.8 - $p}]
  pair l $y2 {g_dcc[0].g_w[4].u_dc_dat} {g_dcc[0].g_w[5].u_dc_dat}; pair r $y2 {g_dcc[0].g_w[6].u_dc_dat} {g_dcc[0].g_w[7].u_dc_dat} }
dc_tags 0
} else {
# ==== 4 issues: 46 memories.  Fetch reads two banks in a cycle, bank 0 on the left and bank 1 on the right.  Two columns of memories on
# each side, with a strip beside each for its address pins; the middle is as wide as the second level TLB.
set xi [expr {$xl + $w + $g}]; set xj [expr {$xr - $g - $w}]; set xc [expr {$xi + $w + $g}]; set xe [expr {$xj - $g}]
proc quad {side x y a b} { upvar h h ch ch                 ;# as pair, at any x
  if {$side eq "l"} { put $a $x $y R180; put $b $x [expr {$y + $h + $ch}] MY } else { put $a $x $y MX; put $b $x [expr {$y + $h + $ch}] R0 } }
set y0 11.2; set yt [expr {$y0 + $p + 16.8}]; set y1 [expr {$yt + 163.93 + 21.0}]; set ye [expr {$y1 + $p}]; set tw [expr {229.72 + 3.0}]
foreach {b s xa xb} [list 0 l $xl $xi 1 r $xj $xr] {
  foreach {x y n} [list $xa $y0 0 $xb $y0 2 $xa $y1 4 $xb $y1 6] { quad $s $x $y "g_icw\[$n\].g_b\[$b\].u_ic_dat" "g_icw\[[expr {$n + 1}]\].g_b\[$b\].u_ic_dat" }
  foreach {x t} [list $xa 0 $xb 2] {                         ;# at the side of the pair that is nearer to the middle
    set x0 [expr {$s eq "l" ? $x + $w - 229.72 - $tw : $x}]; set o [expr {$s eq "l" ? "R0" : "MY"}]
    put "g_bp\[$b\].g_tage\[$t\].u_tage" $x0 $yt $o; put "g_bp\[$b\].g_tage\[[expr {$t + 1}]\].u_tage" [expr {$x0 + $tw}] $yt $o }
  set x0 [expr {$s eq "l" ? $xc : $xe - 388.0}]
  put "g_bp\[$b\].g_btb\[0\].g_m\[0\].u_btb" $x0 $y0 R0; put "g_bp\[$b\].g_btb\[1\].g_m\[0\].u_btb" $x0 [expr {$ye - 244.05}] MX
  set yb [expr {($y0 + $ye - 299.13) / 2}]; put "g_bp\[$b\].u_bht" [expr {$s eq "l" ? $xc : $xe - 232.65}] $yb R0
  # the fifth and sixth direction table: between the BHT and the two parts of the BTB, in the middle of these gaps
  set x0 [expr {$s eq "l" ? $xc : $xe - 229.72}]; set o [expr {$s eq "l" ? "R0" : "MY"}]
  if {[has "g_bp\[$b\].g_tage\[4\].u_tage"]} { put "g_bp\[$b\].g_tage\[4\].u_tage" $x0 [expr {($y0 + 244.05 + $yb - 163.93) / 2}] $o }
  if {[has "g_bp\[$b\].g_tage\[5\].u_tage"]} { put "g_bp\[$b\].g_tage\[5\].u_tage" $x0 [expr {($yb + 299.13 + $ye - 244.05 - 163.93) / 2}] $o } }
put u_ic_tag [expr {($opt(w) - 733.31) / 2}] [expr {$ye + 21.0}] R0
# load and store along the top edge: copy 0 on the left, copy 1 on the right, second level TLB and tags in the middle
set y3 [expr {$opt(h) - 11.2 - $p}]; set yl [expr {$opt(h) - 11.2 - 261.665}]
foreach {c s xa xb} [list 0 l $xl $xi 1 r $xj $xr] {
  quad $s $xa $y3 "g_dcc\[$c\].g_w\[0\].u_dc_dat" "g_dcc\[$c\].g_w\[1\].u_dc_dat"
  quad $s $xb $y3 "g_dcc\[$c\].g_w\[2\].u_dc_dat" "g_dcc\[$c\].g_w\[3\].u_dc_dat"
  if {$ways == 8} { set y2 [expr {$y3 - 16.8 - $p}]          ;# a second row below
    quad $s $xa $y2 "g_dcc\[$c\].g_w\[4\].u_dc_dat" "g_dcc\[$c\].g_w\[5\].u_dc_dat"
    quad $s $xb $y2 "g_dcc\[$c\].g_w\[6\].u_dc_dat" "g_dcc\[$c\].g_w\[7\].u_dc_dat" } }
put u_stlb [expr {($opt(w) - 893.58) / 2}] $yl R0
dc_tags {0 1}
}
