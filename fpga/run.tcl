# Loads a program into the DDR4 over the JTAG cable of the FPGA, starts it, and prints what it writes to the UART; called by
# flow.tcl.  The other side is lv_soc_load.sv.
#   prog: ELF or binary    addr: address of a binary    a1: second argument of the program

# the parts of a program: {address data} ..., the start address, and the largest region of zeros {address length}
proc read_program {file addr} {
  set f [open $file rb]; set d [read $f]; close $f
  if {[string range $d 0 3] ne "\x7fELF"} { return [list [list $addr $d] $addr {0 0}] }
  binary scan $d @24wuwu entry phoff
  binary scan $d @54susu phsize phnum
  set parts {}; set zero {0 0}
  for {set i 0} {$i < $phnum} {incr i} {
    binary scan $d @[expr {$phoff + $i * $phsize}]iuiuwuwuwuwuwu type flags off vaddr paddr fsize msize
    if {$type != 1 || $msize == 0} continue
    if {$fsize} { lappend parts $paddr [string range $d $off [expr {$off + $fsize - 1}]] }
    set z [list [expr {$paddr + $fsize}] [expr {$msize - $fsize}]]
    if {[lindex $z 1] > [lindex $zero 1]} { lassign [list $z $zero] zero z }
    if {[lindex $z 1]} { lappend parts [lindex $z 0] [string repeat \0 [lindex $z 1]] }
  }
  return [list $parts $entry $zero]
}

# one burst; the words are numbers of 16 hexadecimal digits, the first one for the lowest address
array set up {write 0 read 0}                         ;# 1: Vivado puts the word with the lowest address at the left
proc axi {type addr n args} {
  create_hw_axi_txn -force $type [get_hw_axis] -type $type -address [format %08x $addr] -len $n {*}$args
  set t [get_hw_axi_txns $type]
  run_hw_axi $t
  foreach o [list $t [get_hw_axis]] {
    foreach p {STATUS.BRESP STATUS.RRESP} {
      if {[lsearch [list_property $o] $p] >= 0 && [string match *ERR* [get_property $p $o]]} { error "$type at [format %08x $addr]: [get_property $p $o]" }
    }
  }
  return $t
}
proc axi_write {addr words} {
  global up
  if {!$up(write)} { set words [lreverse $words] }    ;# not with expr, it would change a single word to a number
  axi write $addr [llength $words] -data [join $words _]
}
proc axi_read {addr n} {
  global up
  set d [string map {_ {} { } {}} [get_property DATA [axi read $addr $n]]]
  if {[string length $d] != 16 * $n} { error "read at [format %08x $addr]: [string length $d] digits instead of [expr {16 * $n}]" }
  set w [regexp -all -inline .{16} $d]
  if {!$up(read)} { set w [lreverse $w] }
  return $w
}
proc hex64 {v} { return [format %016llx $v] }

proc run_program {file addr a1} {
  global up
  set_msg_config -id {Labtoolstcl 44-481} -suppress           ;# the data of every transfer
  lassign [read_program $file $addr] parts entry zero
  if {[llength [get_hw_axis -quiet]] != 1} { error "no Tessara-RV64 in the FPGA: make prog first" }
  axi_write 0 [list [hex64 1]]                                  ;# hold the core
  # the order of the words in a burst: ask the hardware
  axi_write 8 [list [hex64 1] [hex64 2]]
  set up(write) [expr {[expr 0x[lindex [axi_read 8 1] 0]] == 2}]
  axi_write 8 [list [hex64 1] [hex64 2]]
  set up(read) [expr {[expr 0x[lindex [axi_read 8 2] 0]] == 2}]
  if {[axi_read 8 2] ne [list [hex64 1] [hex64 2]]} { error "the loader in the FPGA does not answer as expected: [axi_read 8 2]" }
  set st 0
  for {set i 0} {$i < 100 && ($st & 6) != 6} {incr i} { set st [expr 0x[lindex [axi_read 0 1] 0]]; after 20 }
  if {($st & 6) != 6} { error "the DDR4 memory is not ready (status $st)" }

  set total 0; set t0 [clock milliseconds]
  foreach {a d} $parts { incr total [string length $d] }
  set done 0
  foreach {a d} $parts {
    if {$a < 0x80000000 || $a + [string length $d] > 0xc0000000} { error "[format %x $a] is not in the DDR4 memory" }
    if {$a % 8} { error "[format %x $a]: the parts of a program have to start with a multiple of 8" }
    append d [string repeat \0 [expr {-[string length $d] % 8}]]
    binary scan $d wu* words
    set n [llength $words]
    for {set i 0} {$i < $n} {} {
      set k [expr {min(256 - ($a + 8 * $i) / 8 % 256, $n - $i)}]            ;# a burst stays in its 2 KiB
      set l {}
      foreach x [lrange $words $i [expr {$i + $k - 1}]] { lappend l [hex64 $x] }
      axi_write [expr {$a + 8 * $i}] $l
      incr i $k; incr done [expr {8 * $k}]
      if {$i % 8192 < $k} { puts -nonewline "\r== $done of $total bytes"; flush stdout }
    }
  }
  set ms [expr {max(1, [clock milliseconds] - $t0)}]
  puts "\r== $done bytes in [format %.1f [expr {$ms / 1000.0}]] s, start at [format %x $entry]; end with Ctrl-C"
  axi_write 8 [list [hex64 $entry] [hex64 $a1] [hex64 [lindex $zero 0]] [hex64 [lindex $zero 1]]]
  axi_write 0 [list [hex64 0]]

  # the console, until the program says that it has ended
  set ended 0
  while {1} {
    set got 0
    foreach w [axi_read 0x1000 128] {
      set c [expr 0x$w]
      if {$c & 0x100} { incr got; if {($c & 255) != 13} { puts -nonewline [format %c [expr {$c & 255}]] } }
    }
    flush stdout
    if {$got == 128} continue
    if {$ended} break
    set st [expr 0x[lindex [axi_read 0 1] 0]]
    if {$st & 8} { set ended 1 } elseif {!$got} { after 50 }
  }
  say [expr {$st & 16 ? "the program has ended with an error" : "the program has ended"}]
  return [expr {$st & 16 ? 1 : 0}]
}
